import Foundation
import CallKit

/// Orchestrates the call lifecycle: incoming VoIP pushes, outgoing call
/// creation, CallKit <-> API action mapping, and frame routing into the active
/// CallSession. One screen-level overlay (incoming call sheet or the live call
/// screen) is exposed via `overlay` for RootView to present.
@MainActor
final class CallCenter: ObservableObject {
    enum Overlay: Identifiable {
        case incoming(Call)
        case live(CallSession)

        var id: String {
            switch self {
            case .incoming(let call): return "incoming-\(call.id)"
            case .live(let session): return "live-\(session.id)"
            }
        }
    }

    @Published var overlay: Overlay?
    @Published private(set) var activeSession: CallSession?

    /// Dependencies, attached by AppStateStore on sign-in.
    var api: APIClient?
    var webSocket: WebSocketClient?
    weak var appState: AppStateStore?

    let callKit: CallKitManager
    private var sessionsByCallId: [String: CallSession] = [:]
    private var pendingOutgoingAgent: Agent?
    private let ringbackPlayer = CallRingbackPlayer()

    init(callKit: CallKitManager) {
        self.callKit = callKit
        callKit.center = self
    }

    // MARK: - Incoming (VoIP push / WS call frame)

    /// Runs inside the PushKit handler: reports to CallKit synchronously, then
    /// surfaces the in-app IncomingCallView when the app is foregrounded.
    func handleIncomingPush(_ call: Call) {
        ringbackPlayer.stop()
        guard sessionsByCallId[call.id] == nil else { return }
        callKit.reportIncoming(call)
        overlay = .incoming(call)
        Haptics.warning()
        appState?.addActivity(entry: ActivityEntryItem(
            at: call.startedAt ?? now(),
            kind: .call,
            title: "Incoming call from \(call.agentName ?? "agent")",
            detail: nil,
            threadId: nil,
            messageId: nil,
            options: nil
        ))
    }

    /// WS `call` frames — the single source of truth for call state.
    func handleCallFrame(_ call: Call) {
        if let session = sessionsByCallId[call.id] {
            session.applyCall(call)
            appState?.upsertCall(call)
            return
        }

        switch call.status {
        case .ringing:
            // An incoming ring we have no session for: it must have arrived via
            // VoIP push; if it didn't (WS-only path), report it now.
            if call.direction == .incoming, overlay == nil {
                handleIncomingPush(call)
            }
        case .active, .ended, .missed, .declined, .failed:
            break
        }
        appState?.upsertCall(call)
    }

    /// WS `call.transcript` frames.
    func handleTranscript(callId: String, role: String, text: String) {
        sessionsByCallId[callId]?.appendTranscript(role: role, text: text)
        appState?.appendCallTranscript(callId: callId, role: role, text: text)
    }

    /// WS `call.audio` frames (bridge TTS output).
    func routeAudio(callId: String, data: Data) {
        sessionsByCallId[callId]?.ingestRemoteAudio(data)
    }

    /// `omb` `live.call` frames (native mode state).
    func handleLiveCallFrame(callId: String?, payload: JSONValue) {
        guard let id = callId ?? payload["callId"]?.stringValue else { return }
        sessionsByCallId[id]?.applyLiveCall(payload: payload)
    }

    // MARK: - Outgoing

    func startOutgoing(agent: Agent, mode: VoiceConfig.CallMode?) async throws {
        let resolvedMode: Call.Mode = {
            switch mode ?? appState?.voiceConfig?.mode {
            // The iOS app currently has a working backend-relayed audio path
            // (Deepgram STT + OMB conversation + configured TTS) for CallKit.
            // OMB's native live endpoint speaks WebRTC SDP, while this app's
            // old native connector expects a WebSocket URL; selecting native
            // here causes an invalid request / incompatible transport.
            // Keep the system CallKit experience, but use the supported bridge
            // transport until a real iOS WebRTC client is integrated.
            case .native: return .bridge
            case .livekit: return .livekit
            default: return .bridge
            }
        }()

        let response = try await api?.createCall(CreateCallRequest(
            agentId: agent.id,
            mode: resolvedMode.rawValue
        ))

        guard let call = response?.call else {
            throw APIError.network("Server did not return a call")
        }

        pendingOutgoingAgent = agent
        let session = CallSession(
            call: call,
            sessionPayload: response?.session,
            room: response?.room,
            center: self
        )
        sessionsByCallId[call.id] = session
        activeSession = session
        overlay = .live(session)
        callKit.reportOutgoingStarted(call)

        // The transaction also surfaces the call in Recents and lets the user
        // control it from the system UI.
        let uuid = callKit.uuid(forCallId: call.id)
        let handle = CXHandle(type: .generic, value: session.agentName)
        let startAction = CXStartCallAction(call: uuid, handle: handle)
        startAction.isVideo = false
        callKit.callController.request(CXTransaction(action: startAction)) { _ in }

        if call.status == .active {
            session.markActive()
        } else {
            session.requestAudioStart(kitManaged: true)
        }
        appState?.upsertCall(call)

        // The callee is a bot, so nobody will pick up on the far end: the client
        // must answer immediately after creating the call. The answer request is
        // what marks the call active server-side and starts the selected
        // audio transport (bridge or LiveKit); without it the call would ring
        // until the server sweeps it as missed.
        do {
            let answered = try await api?.answerCall(id: call.id)
            if let answered {
                session.applyAnswer(answered)
                appState?.upsertCall(answered.call)
                if answered.call.status == .active, answered.call.mode == .bridge {
                    webSocket?.attachCall(callId: call.id)
                }
            }
        } catch {
            // Surface the real failure instead of ringing forever.
            session.markEnded(reason: "Bot unavailable — \(error.localizedDescription)", reportToCallKit: true)
            appState?.pushBanner(
                BannerData(title: "Call failed", message: error.localizedDescription, tone: .danger, threadId: nil)
            )
        }
    }

    /// CXStartCallAction fulfilled — nothing else to do; the audio session is
    /// activated when the server reports the call active.
    func startCallActionFulfilled() {
        activeSession?.markConnecting()
    }

    /// CallKit has activated the call audio route. Ring outgoing calls until
    /// the server confirms that the agent answered.
    func audioSessionDidActivate() {
        guard let session = activeSession else { return }
        if session.call.direction == .outgoing,
           (session.state == .ringing || session.state == .connecting) {
            ringbackPlayer.start()
        }
        session.audioActivated()
    }

    func stopRingback() {
        ringbackPlayer.stop()
    }

    // MARK: - Accept / decline / end

    /// From IncomingCallView (in-app UI).
    func acceptIncoming(call: Call) async {
        do {
            let response = try await api?.answerCall(id: call.id)
            let updated = response?.call ?? call
            let session = CallSession(
                call: updated,
                sessionPayload: response?.session,
                room: nil,
                center: self
            )
            sessionsByCallId[updated.id] = session
            activeSession = session
            overlay = .live(session)
            appState?.upsertCall(updated)
            if updated.status == .active {
                session.markActive()
            }
            // Bridge mode audio: CallKit already activated the session in the
            // CXAnswerCallAction path; for in-app accept we still need the
            // engine, so start it (CallKit didActivate will no-op).
            session.requestAudioStart(kitManaged: true)
            // The server routes call.audio only after call.attach on an active
            // bridge call — attach now that the call is answered.
            if updated.mode == .bridge {
                webSocket?.attachCall(callId: updated.id)
            }
        } catch {
            callKit.reportEnded(callId: call.id, reason: .failed)
            overlay = nil
            appState?.pushBanner(
                BannerData(title: "Could not answer call", message: error.localizedDescription, tone: .danger, threadId: nil)
            )
        }
    }

    /// From CXAnswerCallAction.
    func answerFromCallKit(uuid: UUID) async {
        guard let callId = callKit.callId(for: uuid) else { return }
        if case .incoming(let call) = overlay, call.id == callId {
            await acceptIncoming(call: call)
        } else if let session = sessionsByCallId[callId] {
            session.markActive()
            session.requestAudioStart(kitManaged: true)
        }
    }

    func declineIncoming(call: Call) async {
        overlay = nil
        callKit.reportEnded(callId: call.id, reason: .declinedElsewhere)
        do {
            let updated = try await api?.declineCall(id: call.id)
            if let updated { appState?.upsertCall(updated) }
        } catch {
            // Server may already have timed the ring out; nothing to recover.
        }
        appState?.addActivity(entry: ActivityEntryItem(
            at: now(),
            kind: .call,
            title: "Declined call from \(call.agentName ?? "agent")",
            detail: nil,
            threadId: nil,
            messageId: nil,
            options: nil
        ))
    }

    /// From CallScreen or CXEndCallAction. `callId == nil` ends whatever is live.
    func hangUp(callId: String?, reason: String? = "client_hangup") async {
        let id = callId ?? activeSession?.id ?? (sessionsByCallId.values.first { $0.state != .ended }?.id)
        guard let id else { return }
        if let session = sessionsByCallId[id] {
            session.markEnded(reason: "Call ended", reportToCallKit: false)
        }
        callKit.reportEnded(callId: id, reason: .remoteEnded)
        callKit.requestEnd(callId: id)
        do {
            let updated = try await api?.endCall(id: id, reason: reason)
            if let updated { appState?.upsertCall(updated) }
        } catch {
            // Best-effort: the watchdog on the server will reconcile.
        }
        dismissAfterDelay()
    }

    /// From CXEndCallAction.
    func endFromCallKit(uuid: UUID) async {
        guard let callId = callKit.callId(for: uuid) else { return }
        await hangUp(callId: callId, reason: "client_hangup")
    }

    func setMutedFromCallKit(_ muted: Bool) {
        activeSession?.setMuted(muted)
    }

    func providerDidReset() {
        ringbackPlayer.stop()
        for (_, session) in sessionsByCallId {
            session.markEnded(reason: "Call ended", reportToCallKit: false)
        }
        sessionsByCallId.removeAll()
        activeSession = nil
        overlay = nil
    }

    /// Called by the session when it reaches .ended.
    func sessionDidEnd(_ session: CallSession) {
        sessionsByCallId.removeValue(forKey: session.id)
        if activeSession?.id == session.id {
            activeSession = nil
        }
        dismissAfterDelay()
    }

    func teardownAll() {
        ringbackPlayer.stop()
        for (_, session) in sessionsByCallId {
            session.markEnded(reason: "Signed out", reportToCallKit: false)
        }
        sessionsByCallId.removeAll()
        activeSession = nil
        overlay = nil
    }

    private func dismissAfterDelay() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            if case .live(let session) = overlay, session.state == .ended {
                overlay = nil
            }
            if case .incoming = overlay {
                // Incoming views clear themselves via decline/accept.
            }
        }
    }

    private func now() -> Double {
        Date().timeIntervalSince1970 * 1000
    }
}
