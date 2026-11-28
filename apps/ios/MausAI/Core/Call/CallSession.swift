import AVFoundation
import Combine
import Foundation

/// Helpers to interpret the OMB live-session payload returned by
/// `POST /api/calls` for native calls. The exact protocol lives in
/// docs/OPENMAUSBOT-INTEGRATION.md, which may not be present — every lookup
/// here degrades gracefully.
enum LiveSessionInfo {
    /// Recursively searches for a string that looks like a WebSocket/HTTP URL.
    static func webSocketURL(in value: JSONValue?) -> URL? {
        guard let value else { return nil }
        var queue: [JSONValue] = [value]
        var seen = 0
        while !queue.isEmpty, seen < 64 {
            seen += 1
            let current = queue.removeFirst()
            switch current {
            case .string(let string):
                if let url = URL(string: string), url.scheme != nil,
                   url.scheme?.hasPrefix("ws") == true || url.scheme?.hasPrefix("http") == true {
                    return url
                }
            case .object(let object):
                for (key, next) in object {
                    if key.lowercased().contains("url") || key.lowercased().contains("ws") || key.lowercased().contains("endpoint") {
                        queue.insert(next, at: 0) // URL-ish keys get priority
                    } else {
                        queue.append(next)
                    }
                }
            case .array(let array):
                queue.append(contentsOf: array)
            default:
                continue
            }
        }
        return nil
    }

    /// OpenAI-Realtime-style fields (model / instructions / voice) hint that
    /// the session speaks the realtime audio protocol we can bridge directly.
    static func looksLikeRealtime(_ value: JSONValue?) -> Bool {
        guard let object = value?.objectValue else { return false }
        let keys = Set(object.keys.map { $0.lowercased() })
        return keys.contains("model") || keys.contains("instructions") || keys.contains("voice")
    }

    static func modelName(_ value: JSONValue?) -> String? {
        value?["model"]?.stringValue ?? value?["model"]?.objectValue?["model"]?.stringValue
    }
}

/// Native (OpenAI-Realtime-style) live-session connector. Best effort: if the
/// session payload exposes a WebSocket URL we stream 16 kHz PCM16 mic audio as
/// base64 frames and play back any audio deltas the server sends. Unknown
/// frames are ignored, so an unexpected protocol degrades to a silent,
/// state-only call instead of failing.
final class NativeConnector: NSObject, @unchecked Sendable {
    private let url: URL
    private let mic: AudioEngine
    private let lock = NSLock()
    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private var closed = false

    var onState: ((String) -> Void)?

    init(url: URL, mic: AudioEngine) {
        self.url = url
        self.mic = mic
        super.init()
    }

    func connect() {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        let urlSession = URLSession(configuration: .default)
        session = urlSession
        let wsTask = urlSession.webSocketTask(with: url)
        task = wsTask
        lock.unlock()

        wsTask.resume()
        onState?("connecting")

        mic.onMicChunk = { [weak self] data in
            self?.sendMic(data)
        }
        pump()
    }

    func close() {
        lock.lock()
        closed = true
        lock.unlock()
        mic.onMicChunk = nil
        task?.cancel(with: .goingAway, reason: nil)
    }

    private func sendMic(_ data: Data) {
        guard let task = currentTask() else { return }
        let payload: [String: Any] = [
            "type": "input_audio_buffer.append",
            "audio": data.base64EncodedString(),
        ]
        guard let json = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: json, encoding: .utf8) else { return }
        Task { try? await task.send(.string(text)) }
    }

    private func currentTask() -> URLSessionWebSocketTask? {
        lock.lock(); defer { lock.unlock() }
        return task
    }

    private func pump() {
        guard let task = currentTask() else { return }
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    self.ingest(text)
                case .data(let data):
                    self.ingest(String(decoding: data, as: UTF8.self))
                @unknown default:
                    break
                }
                self.pump()
            case .failure:
                self.onState?("closed")
            }
        }
    }

    private func ingest(_ text: String) {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let type = object["type"] as? String ?? ""
        var candidates: [String] = []
        if let delta = object["delta"] as? String { candidates.append(delta) }
        if let audio = object["audio"] as? String { candidates.append(audio) }
        if let event = object["event"] as? [String: Any] {
            if let delta = event["delta"] as? String { candidates.append(delta) }
        }
        if type.contains("audio"), let base64 = candidates.first,
           let pcm = Data(base64Encoded: base64) {
            onRemoteAudio?(pcm)
        }
        if !type.isEmpty {
            onState?(type)
        }
    }

    var onRemoteAudio: ((Data) -> Void)?
}

/// One in-flight call. Orchestrates the mode-specific audio path, the duration
/// timer, the waveform meter and the transcript ticker. Driven by CallCenter
/// (which routes WS frames and CallKit events into it).
@MainActor
final class CallSession: ObservableObject, Identifiable {
    enum State: Equatable {
        case ringing
        case connecting
        case active
        case ended
    }

    let id: String
    @Published var call: Call {
        didSet {
            if call.agentName != oldValue.agentName || call.agentAvatarUrl != oldValue.agentAvatarUrl {
                agentName = call.agentName ?? agentName
            }
        }
    }
    @Published private(set) var state: State = .ringing
    @Published private(set) var muted = false
    @Published private(set) var speakerOn = true
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var bars: [Double] = Array(repeating: 0.06, count: 28)
    @Published private(set) var transcript: [TranscriptLine] = []
    @Published private(set) var statusLine: String
    @Published var failureMessage: String?

    let mode: Call.Mode
    private(set) var agentName: String
    /// Native live-session credentials. Outgoing calls receive them from the
    /// answer response after the call is created, via `applyAnswer`.
    private(set) var sessionPayload: JSONValue?
    private(set) var liveKitRoom: LiveKitRoom?

    weak var center: CallCenter?
    private(set) var audioEngine: AudioEngine?
    private(set) var nativeConnector: NativeConnector?

    private var timerTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?
    private var lastBarAt = Date.distantPast
    private var kitManaged = false // true when CallKit owns audio activation
    private var audioRequested = false
    private var endedLocally = false

    init(call: Call, sessionPayload: JSONValue? = nil, room: LiveKitRoom? = nil, center: CallCenter?) {
        self.id = call.id
        self.call = call
        self.mode = call.mode
        self.agentName = call.agentName ?? "Agent"
        self.sessionPayload = sessionPayload
        self.liveKitRoom = room
        self.center = center
        let initial: State = call.status == .active ? .active : .ringing
        self.state = call.status == .ringing ? .ringing : initial
        self.statusLine = initial == .active ? "Connected" : (call.direction == .incoming ? "Incoming call" : "Calling…")
        if let existing = call.transcript {
            transcript = existing
        }
        if call.status == .active {
            startTimer()
        } else {
            startWatchdog()
        }
    }

    // MARK: - State transitions (called by CallCenter)

    func applyCall(_ updated: Call) {
        call = updated
        switch updated.status {
        case .ringing:
            state = .ringing
            statusLine = call.direction == .incoming ? "Incoming call" : "Calling…"
        case .active:
            markActive()
        case .ended, .missed, .declined, .failed:
            markEnded(call: updated)
        }
    }

    /// Outgoing flow: the server answers the call right after it is created.
    /// Applies the fresh call state (active + minted native session payload)
    /// and connects the native audio path when the payload carries a URL.
    func applyAnswer(_ response: AnswerCallResponse) {
        guard state != .ended else { return }
        call = response.call
        if let payload = response.session { sessionPayload = payload }
        if mode == .native, nativeConnector == nil {
            startNativePath()
        }
        switch response.call.status {
        case .active:
            markActive()
        case .ringing:
            statusLine = call.direction == .incoming ? "Incoming call" : "Calling…"
        case .ended, .missed, .declined, .failed:
            markEnded(call: response.call)
        }
    }

    func markConnecting() {
        guard state == .ringing else { return }
        state = .connecting
        statusLine = "Connecting…"
    }

    func markActive() {
        guard state != .ended else { return }
        state = .active
        statusLine = "Connected"
        center?.stopRingback()
        center?.callKit.reportConnected(callId: id)
        startTimer()
    }

    func markEnded(call updated: Call) {
        guard state != .ended else { return }
        call = updated
        markEnded(
            reason: updated.endReason ?? Self.reasonText(for: updated.status),
            reportToCallKit: true
        )
    }

    func markEnded(reason: String?, reportToCallKit: Bool = true) {
        guard state != .ended else { return }
        endedLocally = true
        state = .ended
        statusLine = reason ?? "Call ended"
        center?.stopRingback()
        timerTask?.cancel()
        watchdogTask?.cancel()
        if reportToCallKit {
            center?.callKit.reportEnded(callId: id, reason: .remoteEnded)
        }
        center?.webSocket?.detachCall(callId: id)
        teardownAudio()
        center?.sessionDidEnd(self)
    }

    private static func reasonText(for status: Call.Status) -> String {
        switch status {
        case .missed: return "Missed call"
        case .declined: return "Declined"
        case .failed: return "Call failed"
        default: return "Call ended"
        }
    }

    // MARK: - Audio paths

    /// Starts the audio pipeline for the call's mode. For CallKit-managed calls
    /// the engine is started from `audioActivated()` once the provider activates
    /// the audio session.
    func requestAudioStart(kitManaged: Bool) {
        guard state != .ended else { return }
        audioRequested = true
        self.kitManaged = kitManaged
        switch mode {
        case .bridge:
            if kitManaged {
                // Wait for providerDidActivateAudioSession.
            } else {
                startBridgeEngine()
            }
        case .native:
            startNativePath()
        case .livekit:
            // LiveKit SDK is not bundled; the room payload is shown for
            // transparency and the call state is driven by WS frames.
            statusLine = "LiveKit call"
        }
    }

    /// Called from CXProviderDelegate.audioDidActivate.
    func audioActivated() {
        switch mode {
        case .bridge:
            startBridgeEngine()
        case .native:
            startNativeEngine()
        case .livekit:
            break
        }
    }

    func audioDeactivated() {
        guard mode == .bridge else { return }
        audioEngine?.stop()
    }

    private func startBridgeEngine() {
        guard audioEngine == nil else { return }
        let engine = AudioEngine()
        audioEngine = engine
        engine.onMicLevel = { [weak self] level in
            Task { @MainActor in
                self?.pushBar(Double(level))
            }
        }
        engine.onMicChunk = { [weak self] data in
            guard let self else { return }
            let b64 = data.base64EncodedString()
            Task { @MainActor in
                self.sendAudioChunk(b64)
            }
        }
        engine.onBargeIn = { [weak self] in
            Task { @MainActor in
                self?.sendBargeIn()
            }
        }
        do {
            try engine.start()
        } catch {
            failureMessage = error.localizedDescription
            statusLine = "Audio unavailable"
        }
    }

    private func startNativePath() {
        guard nativeConnector == nil else { return }
        guard let url = LiveSessionInfo.webSocketURL(in: sessionPayload) else {
            // No session credentials yet — outgoing calls receive them with the
            // answer response; `applyAnswer` retries this path.
            return
        }
        statusLine = "Live call"
        let engine = audioEngine ?? AudioEngine()
        audioEngine = engine
        engine.onMicLevel = { [weak self] level in
            Task { @MainActor in
                self?.pushBar(Double(level))
            }
        }
        let connector = NativeConnector(url: url, mic: engine)
        nativeConnector = connector
        connector.onRemoteAudio = { [weak self] pcm in
            Task { @MainActor in
                self?.ingestRemoteAudio(pcm)
            }
        }
        connector.onState = { [weak self] stateText in
            Task { @MainActor in
                if stateText == "connecting" { return }
                if stateText == "closed" {
                    self?.failureMessage = "Live session closed"
                }
            }
        }
        connector.connect() // owns mic.onMicChunk from here on
        if !kitManaged {
            startNativeEngine()
        }
    }

    /// Starts the shared audio engine for native mode. The connector keeps
    /// ownership of `onMicChunk` (mic audio goes to the live session, not the
    /// WS bridge), so only the engine lifecycle is handled here.
    private func startNativeEngine() {
        let engine = audioEngine ?? AudioEngine()
        audioEngine = engine
        do {
            try engine.start()
        } catch {
            failureMessage = error.localizedDescription
            statusLine = "Audio unavailable"
        }
    }

    private func startTimer() {
        guard timerTask == nil else { return }
        let start = call.answeredAt.map { Fmt.date(ms: $0) } ?? Date()
        timerTask = Task { [weak self] in
            while await (self?.state ?? .ended) == .active {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self else { return }
                self.elapsed = Date().timeIntervalSince(start)
                self.decayBars()
            }
        }
    }

    /// No-answer watchdog: if a call still rings after 60s the client gives up
    /// (the server marks missed at 45s and will push an update).
    private func startWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard let self else { return }
            let current = await self.state
            guard current == .ringing || current == .connecting else { return }
            await self.markEnded(reason: "No answer", reportToCallKit: true)
            await self.center?.hangUp(callId: self.id, reason: "timeout")
        }
    }

    // MARK: - Controls

    func setMuted(_ newMuted: Bool) {
        muted = newMuted
        audioEngine?.setMicEnabled(!newMuted)
        center?.webSocket?.sendCallControl(callId: id, event: newMuted ? "mute" : "unmute")
    }

    func toggleSpeaker() {
        speakerOn.toggle()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.overrideOutputAudioPort(speakerOn ? .speaker : .none)
        } catch {
            // Keep UI state truthful if the override fails.
            speakerOn.toggle()
        }
    }

    // MARK: - Data ingestion

    func ingestRemoteAudio(_ data: Data) {
        guard state == .active || state == .connecting else { return }
        audioEngine?.play(pcm16: data)
        pushBar(0.7)
    }

    func appendTranscript(role: String, text: String) {
        let line = TranscriptLine(role: role, text: text, at: Date().timeIntervalSince1970 * 1000)
        transcript.append(line)
        if call.transcript == nil { call.transcript = [] }
        call.transcript?.append(line)
    }

    /// Applies an `omb` `live.call` frame (native mode state).
    func applyLiveCall(payload: JSONValue) {
        if let stateText = payload["state"]?.stringValue ?? payload["status"]?.stringValue {
            switch stateText.lowercased() {
            case "active", "connected", "open":
                markActive()
            case "ended", "closed", "failed":
                markEnded(reason: "Call ended")
            default:
                break
            }
        }
        if let text = payload["transcript"]?.stringValue ?? payload["text"]?.stringValue {
            appendTranscript(role: payload["role"]?.stringValue ?? "agent", text: text)
        }
    }

    // MARK: - Internals

    private func sendAudioChunk(_ base64: String) {
        guard mode == .bridge, state == .active || state == .connecting, !muted else { return }
        center?.webSocket?.sendCallAudio(callId: id, base64Audio: base64)
    }

    private func sendBargeIn() {
        center?.webSocket?.sendCallControl(callId: id, event: "barge_in")
    }

    private func pushBar(_ level: Double) {
        let now = Date()
        guard now.timeIntervalSince(lastBarAt) > 0.06 else { return }
        lastBarAt = now
        let clamped = min(1.0, max(0.05, level))
        bars.removeFirst()
        bars.append(clamped)
    }

    private func decayBars() {
        bars = bars.map { max(0.05, $0 * 0.82) }
    }

    private func teardownAudio() {
        nativeConnector?.close()
        nativeConnector = nil
        audioEngine?.cancelRemote()
        audioEngine?.stop()
        audioEngine = nil
        timerTask?.cancel()
        watchdogTask?.cancel()
    }

    deinit {
        timerTask?.cancel()
        watchdogTask?.cancel()
    }
}
