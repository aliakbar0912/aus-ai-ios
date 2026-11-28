import CallKit
import AVFoundation

/// CXProvider + CXCallController integration.
///
/// Lifecycle rules honored here:
///  - `reportNewIncomingCall` is called synchronously inside the PushKit VoIP
///    push handler (see VoIPManager → CallCenter.handleIncomingPush).
///  - CX actions (answer/end/mute) are fulfilled promptly and handed to
///    CallCenter on the main actor.
///  - Audio session activation for bridge mode happens in
///    `provider(_:didActivate:)` as required by CallKit.
final class CallKitManager: NSObject, CXProviderDelegate {
    let provider: CXProvider
    let callController = CXCallController()

    /// Set by CallCenter right after construction.
    weak var center: CallCenter?

    private let lock = NSLock()
    private var uuidByCallId: [String: UUID] = [:]
    private var callIdByUuid: [UUID: String] = [:]

    override init() {
        let configuration = CXProviderConfiguration(localizedName: "MAUS AI")
        configuration.maximumCallsPerCallGroup = 1
        configuration.maximumCallGroups = 2
        configuration.includesCallsInRecents = true
        configuration.supportedHandleTypes = [.generic, .phoneNumber]
        provider = CXProvider(configuration: configuration)
        super.init()
        provider.setDelegate(self, queue: .main)
    }

    // MARK: - Call ↔ UUID mapping

    /// Call IDs are opaque server strings; the contract suggests deriving the
    /// CX UUID from call.id, which we do when it parses, otherwise we mint a
    /// stable mapping.
    func uuid(forCallId callId: String) -> UUID {
        lock.lock(); defer { lock.unlock() }
        if let existing = uuidByCallId[callId] { return existing }
        let uuid = UUID(uuidString: callId) ?? UUID()
        uuidByCallId[callId] = uuid
        callIdByUuid[uuid] = callId
        return uuid
    }

    func callId(for uuid: UUID) -> String? {
        lock.lock(); defer { lock.unlock() }
        return callIdByUuid[uuid]
    }

    // MARK: - Reporting

    func reportIncoming(_ call: Call) {
        let uuid = uuid(forCallId: call.id)
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: call.agentName ?? "MAUS Agent")
        update.hasVideo = false
        provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
            if let error {
                // iOS may reject duplicates; keep the mapping consistent.
                self?.forget(uuid: uuid)
            }
        }
    }

    func reportOutgoingStarted(_ call: Call) {
        let uuid = uuid(forCallId: call.id)
        provider.reportOutgoingCall(with: uuid, startedConnectingAt: Date())
    }

    func reportConnected(callId: String) {
        let uuid = uuid(forCallId: callId)
        provider.reportOutgoingCall(with: uuid, connectedAt: Date())
    }

    func reportEnded(callId: String, reason: CXCallEndedReason) {
        let uuid = uuid(forCallId: callId)
        provider.reportCall(with: uuid, endedAt: Date(), reason: reason)
        forget(uuid: uuid)
    }

    func requestEnd(callId: String) {
        let uuid = uuid(forCallId: callId)
        let action = CXEndCallAction(call: uuid)
        let transaction = CXTransaction(action: action)
        callController.request(transaction) { _ in }
    }

    private func forget(uuid: UUID) {
        lock.lock(); defer { lock.unlock() }
        if let callId = callIdByUuid[uuid] {
            uuidByCallId.removeValue(forKey: callId)
        }
        callIdByUuid.removeValue(forKey: uuid)
    }

    // MARK: - CXProviderDelegate

    func providerDidReset(_ provider: CXProvider) {
        lock.lock()
        uuidByCallId.removeAll()
        callIdByUuid.removeAll()
        lock.unlock()
        Task { @MainActor in
            self.center?.providerDidReset()
        }
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        // Configure the audio session category before CallKit activates it.
        do {
            try AVAudioSession.sharedInstance().setCategory(
                .playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth]
            )
        } catch {
            // The engine will surface the failure once started.
        }
        action.fulfill()
        let uuid = action.callUUID
        Task { @MainActor in
            await self.center?.answerFromCallKit(uuid: uuid)
        }
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        action.fulfill()
        let uuid = action.callUUID
        Task { @MainActor in
            await self.center?.endFromCallKit(uuid: uuid)
        }
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        action.fulfill()
        let muted = action.isMuted
        Task { @MainActor in
            self.center?.setMutedFromCallKit(muted)
        }
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        action.fulfill()
        // Holding maps to muting: bridge audio has no server-side hold concept.
        let onHold = action.isOnHold
        Task { @MainActor in
            self.center?.setMutedFromCallKit(onHold)
        }
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        // Outgoing calls also need a voice-capable audio category. Without this,
        // CallKit may never activate the session and the ringback player stays silent.
        do {
            try AVAudioSession.sharedInstance().setCategory(
                .playAndRecord,
                mode: .voiceChat,
                options: [.defaultToSpeaker, .allowBluetooth]
            )
        } catch {
            // didActivate / the audio engine will surface any remaining failure.
        }
        action.fulfill()
        Task { @MainActor in
            self.center?.startCallActionFulfilled()
        }
    }

    func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
        action.fulfill()
    }

    func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
        action.fail()
        Task { @MainActor in
            await self.center?.hangUp(callId: nil, reason: "timeout")
        }
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        Task { @MainActor in
            self.center?.audioSessionDidActivate()
        }
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        Task { @MainActor in
            self.center?.activeSession?.audioDeactivated()
        }
    }
}
