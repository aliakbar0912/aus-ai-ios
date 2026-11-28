import Foundation

/// Typed representation of every server → client WebSocket frame in the
/// contract (each carrying a monotonically increasing `seq`).
enum MausSocketFrame: Sendable {
    case hello(seq: Int64, online: JSONValue?)
    case omb(seq: Int64, frame: OmbFrame)
    case call(seq: Int64, call: Call)
    case callTranscript(seq: Int64, callId: String, role: String, text: String)
    case callAudio(seq: Int64, callId: String, audio: Data)
    case notification(seq: Int64, item: NotificationItem)
    case presence(seq: Int64, server: ServerStatus)
    case pong(seq: Int64)
}

/// OpenMausBot server frames arrive as-is inside `{ seq, type: "omb", frame }`.
/// The integration doc is not part of the contract file, so this struct is
/// deliberately lenient: every field is optional and unknown payloads are
/// preserved in `payload` for generic rendering.
struct OmbFrame: Decodable, Sendable {
    private enum CodingKeys: String, CodingKey { case type, kind, botId, agentId, threadId, itemId, id, text, segment, delta, patch, at, message, card, call, state, title, body, messageId, payload }
    let type: String
    let botId: String?
    let agentId: String?
    let threadId: String?
    let itemId: String?
    let id: String?
    let text: String?
    let segment: String?
    let delta: String?
    let patch: String?
    let at: Double?
    let message: Message?
    let card: OptionCard?
    let call: Call?
    let state: String?
    let title: String?
    let body: String?
    let kind: String?
    let messageId: String?
    let payload: JSONValue?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = (try? c.decode(String.self, forKey: .type)) ?? (try? c.decode(String.self, forKey: .kind)) ?? "unknown"
        botId = try? c.decodeIfPresent(String.self, forKey: .botId) ?? nil
        agentId = try? c.decodeIfPresent(String.self, forKey: .agentId) ?? nil
        threadId = try? c.decodeIfPresent(String.self, forKey: .threadId) ?? nil
        itemId = try? c.decodeIfPresent(String.self, forKey: .itemId) ?? nil
        id = try? c.decodeIfPresent(String.self, forKey: .id) ?? nil
        text = try? c.decodeIfPresent(String.self, forKey: .text) ?? nil
        segment = try? c.decodeIfPresent(String.self, forKey: .segment) ?? nil
        delta = try? c.decodeIfPresent(String.self, forKey: .delta) ?? nil
        patch = try? c.decodeIfPresent(String.self, forKey: .patch) ?? nil
        at = try? c.decodeIfPresent(Double.self, forKey: .at) ?? nil
        message = try? c.decodeIfPresent(Message.self, forKey: .message) ?? nil
        card = try? c.decodeIfPresent(OptionCard.self, forKey: .card) ?? nil
        call = try? c.decodeIfPresent(Call.self, forKey: .call) ?? nil
        state = try? c.decodeIfPresent(String.self, forKey: .state) ?? nil
        title = try? c.decodeIfPresent(String.self, forKey: .title) ?? nil
        body = try? c.decodeIfPresent(String.self, forKey: .body) ?? nil
        kind = try? c.decodeIfPresent(String.self, forKey: .kind) ?? nil
        messageId = try? c.decodeIfPresent(String.self, forKey: .messageId) ?? nil
        payload = try? c.decodeIfPresent(JSONValue.self, forKey: .payload) ?? nil
    }

    /// Chunk to append for `message.patch` frames — the OMB layer uses one of
    /// several key names depending on version.
    var patchChunk: String? {
        message?.text ?? [segment, delta, patch, text].compactMap { $0 }.first
    }

    /// The harness wraps message events as { kind, threadId, message }.
    /// Use the nested message id when the outer frame has no itemId.
    var patchItemId: String? { itemId ?? message?.id ?? id }

    var agentKey: String? { botId ?? agentId }
}

/// URLSessionWebSocketTask wrapper with:
///  - `hello` handshake carrying token + lastSeq (server replays missed frames)
///  - 20s contract-level `{type:"ping"}` keepalive
///  - exponential backoff reconnect 1s → 30s
///  - frames delivered on the main queue via callbacks
final class WebSocketClient: NSObject, @unchecked Sendable {
    enum State: String, Sendable {
        case idle, connecting, connected, reconnecting, closed
    }

    // Set by AppStateStore; invoked on the main queue.
    var onFrame: ((MausSocketFrame) -> Void)?
    var onState: ((WebSocketClient.State) -> Void)?
    var tokenProvider: (() async -> String?)?
    var lastSeqPersistence: ((Int64) -> Void)?

    private let lock = NSLock()
    private var _state: State = .idle
    private var url: URL?
    private var userClosed = false
    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private var attempts = 0
    private var lastSeq: Int64 = 0

    private var pingTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?

    var state: State {
        lock.lock(); defer { lock.unlock() }
        return _state
    }

    override init() {
        super.init()
    }

    func connect(to url: URL, initialSeq: Int64) {
        lock.lock()
        self.url = url
        userClosed = false
        attempts = 0
        lastSeq = initialSeq
        lock.unlock()
        open()
    }

    /// User-initiated teardown: disables auto-reconnect.
    func disconnect() {
        lock.lock()
        userClosed = true
        lock.unlock()
        pingTask?.cancel()
        receiveTask?.cancel()
        reconnectTask?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        setState(.closed)
    }

    func sendCallAudio(callId: String, base64Audio: String) {
        Task {
            await send(json: ["type": "call.audio", "callId": callId, "audio": base64Audio])
        }
    }

    func sendCallControl(callId: String, event: String) {
        Task {
            await send(json: ["type": "call.control", "callId": callId, "event": event])
        }
    }

    /// Id of the active bridge-mode call (set by CallCenter). The server only
    /// routes `call.audio` after a `call.attach` on an active bridge call, and
    /// drops the attach on socket close — so it is re-sent after every
    /// (re)connect in `ingest` when a hello arrives.
    private var activeBridgeCallId: String?

    func attachCall(callId: String) {
        lock.lock()
        activeBridgeCallId = callId
        lock.unlock()
        Task {
            await send(json: ["type": "call.attach", "callId": callId])
        }
    }

    func detachCall(callId: String) {
        lock.lock()
        if activeBridgeCallId == callId { activeBridgeCallId = nil }
        lock.unlock()
    }

    // MARK: - Internals

    private func open() {
        guard let url else { return }
        setState(.connecting)
        let session = self.session ?? URLSession(configuration: .default)
        lock.lock()
        self.session = session
        let wsTask = session.webSocketTask(with: url)
        task = wsTask
        lock.unlock()

        Task {
            guard let token = await self.tokenProvider?() else {
                // Not signed in (yet) — stop quietly instead of reconnect-spamming.
                await self.quietStop()
                return
            }
            await self.send(json: [
                "type": "hello",
                "token": token,
                "lastSeq": self.lastSeq,
            ])
            self.startPingLoop()
            self.startReceiveLoop()
        }
    }

    private func quietStop() {
        lock.lock()
        userClosed = true
        lock.unlock()
        setState(.idle)
    }

    private func setState(_ newState: State) {
        lock.lock()
        let changed = _state != newState
        _state = newState
        lock.unlock()
        if changed {
            DispatchQueue.main.async { [weak self] in
                self?.onState?(newState)
            }
        }
    }

    private func startPingLoop() {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while await (self?.isConnected() ?? false) {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                await self?.send(json: ["type": "ping"])
            }
        }
    }

    private func isConnected() -> Bool {
        state == .connected || state == .connecting
    }

    private func startReceiveLoop() {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            await self?.pump()
        }
    }

    private func pump() async {
        while true {
            guard let task = currentTask() else { break }
            do {
                let message = try await task.receive()
                switch message {
                case .string(let text):
                    ingest(text)
                case .data(let data):
                    ingest(String(decoding: data, as: UTF8.self))
                @unknown default:
                    continue
                }
            } catch {
                break
            }
        }
        await scheduleReconnect()
    }

    private func currentTask() -> URLSessionWebSocketTask? {
        lock.lock(); defer { lock.unlock() }
        return task
    }

    private func ingest(_ text: String) {
        guard let data = text.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(SocketEnvelope.self, from: data) else {
            return
        }
        if let seq = envelope.seq, seq > lastSeq {
            lastSeq = seq
            let value = seq
            DispatchQueue.main.async { [weak self] in
                self?.lastSeqPersistence?(value)
            }
        }
        let frame = Self.map(envelope, fallbackSeq: lastSeq)
        guard let frame else { return }
        if case .hello = frame {
            attempts = 0
            setState(.connected)
            // A reconnect drops the server-side bridge attach for an ongoing
            // call — re-attach so `call.audio` keeps flowing.
            lock.lock()
            let bridgeCallId = activeBridgeCallId
            lock.unlock()
            if let bridgeCallId {
                Task { [weak self] in
                    await self?.send(json: ["type": "call.attach", "callId": bridgeCallId])
                }
            }
        }
        DispatchQueue.main.async { [weak self] in
            self?.onFrame?(frame)
        }
    }

    private struct SocketEnvelope: Decodable {
        let type: String
        let seq: Int64?
        let frame: OmbFrame?
        let call: Call?
        let callId: String?
        let role: String?
        let text: String?
        let audio: String?
        let server: ServerStatus?
        let online: JSONValue?
        let notification: NotificationItem?

        private enum CodingKeys: String, CodingKey {
            case type, kind, seq, frame, call, callId, role, text, audio, server, online, notification
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // Some gateway builds label the outer envelope with kind.
            // A required type previously caused the entire frame to be dropped.
            type = (try? container.decode(String.self, forKey: .type))
                ?? (try? container.decode(String.self, forKey: .kind))
                ?? "unknown"
            seq = try? container.decodeIfPresent(Int64.self, forKey: .seq) ?? nil
            frame = try? container.decodeIfPresent(OmbFrame.self, forKey: .frame) ?? nil
            call = try? container.decodeIfPresent(Call.self, forKey: .call) ?? nil
            callId = try? container.decodeIfPresent(String.self, forKey: .callId) ?? nil
            role = try? container.decodeIfPresent(String.self, forKey: .role) ?? nil
            text = try? container.decodeIfPresent(String.self, forKey: .text) ?? nil
            audio = try? container.decodeIfPresent(String.self, forKey: .audio) ?? nil
            server = try? container.decodeIfPresent(ServerStatus.self, forKey: .server) ?? nil
            online = try? container.decodeIfPresent(JSONValue.self, forKey: .online) ?? nil
            notification = try? container.decodeIfPresent(NotificationItem.self, forKey: .notification) ?? nil
        }
    }

    private static func map(_ envelope: SocketEnvelope, fallbackSeq: Int64) -> MausSocketFrame? {
        let seq = envelope.seq ?? fallbackSeq
        switch envelope.type {
        case "hello":
            return .hello(seq: seq, online: envelope.online)
        case "omb":
            guard let frame = envelope.frame else { return nil }
            return .omb(seq: seq, frame: frame)
        case "call":
            guard let call = envelope.call else { return nil }
            return .call(seq: seq, call: call)
        case "call.transcript":
            guard let callId = envelope.callId else { return nil }
            return .callTranscript(seq: seq, callId: callId, role: envelope.role ?? "agent", text: envelope.text ?? "")
        case "call.audio":
            guard let callId = envelope.callId, let audio = envelope.audio,
                  let data = Data(base64Encoded: audio) else { return nil }
            return .callAudio(seq: seq, callId: callId, audio: data)
        case "notification":
            guard let item = envelope.notification else { return nil }
            return .notification(seq: seq, item: item)
        case "presence":
            guard let server = envelope.server else { return nil }
            return .presence(seq: seq, server: server)
        case "pong":
            return .pong(seq: seq)
        default:
            return nil
        }
    }

    private func scheduleReconnect() async {
        lock.lock()
        let closed = userClosed
        lock.unlock()
        guard !closed else { return }

        lock.lock()
        attempts += 1
        let attempt = attempts
        lock.unlock()
        setState(.reconnecting)

        // Exponential backoff 1s → 30s with jitter.
        let base = min(30.0, pow(2.0, Double(min(attempt - 1, 6))))
        let delay = base * (0.8 + Double.random(in: 0...0.4))
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))

        lock.lock()
        let stillOpen = !userClosed
        lock.unlock()
        guard stillOpen else { return }
        open()
    }

    private func send(json: [String: Any]) async {
        guard JSONSerialization.isValidJSONObject(json),
              let data = try? JSONSerialization.data(withJSONObject: json),
              let text = String(data: data, encoding: .utf8) else { return }
        guard let task = currentTask() else { return }
        try? await task.send(.string(text))
    }
}
