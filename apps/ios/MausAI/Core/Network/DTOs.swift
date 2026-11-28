import Foundation

// MARK: - JSONValue (tolerant passthrough)

/// Type-erased JSON value used for contract fields whose exact shape belongs
/// to the OpenMausBot passthrough layer (voice configs, skills, mcp-servers,
/// native live-session payloads, …).
enum JSONValue: Codable, Sendable, Hashable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([JSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: JSONValue].self) {
            self = .object(object)
        } else {
            self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var doubleValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    subscript(key: String) -> JSONValue? {
        objectValue?[key]
    }

    var isEmptyPayload: Bool {
        if case .null = self { return true }
        if case .object(let o) = self { return o.isEmpty }
        return false
    }
}

// MARK: - Errors

struct APIErrorBody: Decodable, Sendable {
    struct Detail: Decodable, Sendable {
        let code: String
        let message: String
    }
    let error: Detail
}

// MARK: - Auth & devices

struct AuthResponse: Decodable, Sendable {
    let accessToken: String
    let refreshToken: String
    let device: DeviceInfo?
}

struct BootstrapRequest: Encodable, Sendable {
    var serverName: String?
    var password: String
}

struct LoginRequest: Encodable, Sendable {
    var password: String
    var deviceName: String
    var platform: String = "ios"
}

struct PairClaimRequest: Encodable, Sendable {
    var code: String
    var deviceName: String
    var platform: String = "ios"
}

struct RefreshRequest: Encodable, Sendable {
    var refreshToken: String
}

struct LogoutRequest: Encodable, Sendable {
    var refreshToken: String
}

struct UserSummary: Decodable, Sendable {
    let id: String?
    let name: String?
}

struct DevicePushInfo: Decodable, Sendable {
    let registered: Bool
    let kinds: [String]?
}

struct DeviceInfo: Decodable, Sendable, Identifiable {
    let id: String
    let name: String?
    let platform: String?
    let pairingTag: String?
    let lastSeenAt: Double?
    let createdAt: Double?
    let push: DevicePushInfo?
}

struct PushRegistrationRequest: Encodable, Sendable {
    var token: String
    var platform: String = "ios"
    var environment: String // "sandbox" | "production"
    var voipToken: String?
    var kinds: [String]
}

struct SessionResponse: Decodable, Sendable {
    struct OmbIdentity: Decodable, Sendable {
        let connected: Bool
        let url: String?
        let version: String?
    }
    struct ServerIdentity: Decodable, Sendable {
        let name: String?
        let version: String?
        let omb: OmbIdentity?
    }
    let user: UserSummary?
    let device: DeviceInfo?
    let server: ServerIdentity?
}

// MARK: - Overview / ServerStatus

struct BackendInfo: Decodable, Sendable {
    let version: String?
    let uptimeSec: Double?
}

struct OmbStatus: Decodable, Sendable {
    let connected: Bool
    let url: String?
    let lastEventAt: Double?
    let latencyMs: Double?
    let error: String?
}

struct LivekitStatus: Decodable, Sendable {
    let configured: Bool
}

struct DbStatus: Decodable, Sendable {
    let ok: Bool
    let latencyMs: Double?
}

struct CpuStatus: Decodable, Sendable {
    let percent: Double?
    let cores: Int?
}

struct MemoryStatus: Decodable, Sendable {
    let usedMb: Double?
    let totalMb: Double?
    let percent: Double?
}

struct DiskStatus: Decodable, Sendable {
    let usedGb: Double?
    let totalGb: Double?
    let percent: Double?
}

struct ServerStatus: Decodable, Sendable {
    let backend: BackendInfo?
    let omb: OmbStatus?
    let livekit: LivekitStatus?
    let db: DbStatus?
    let cpu: CpuStatus?
    let memory: MemoryStatus?
    let disk: DiskStatus?
}

struct AgentStats: Decodable, Sendable {
    let total: Int?
    let online: Int?
}

struct TaskStats: Decodable, Sendable {
    let active: Int?
}

struct OverviewResponse: Decodable, Sendable {
    let server: ServerStatus?
    let agents: AgentStats?
    let tasks: TaskStats?
    let recentConversations: [ConversationSummary]?
    let recentCalls: [Call]?
    let notifications: [NotificationItem]?
}

// MARK: - Agents

enum AgentActivity: String, Codable, Sendable, CaseIterable {
    case working
    case waitingOnYou = "waiting-on-you"
    case idle
    case noSignal = "no-signal"
    case dead
    case parked = "parked.computer"

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = AgentActivity(rawValue: raw) ?? .noSignal
    }
}

struct AgentModel: Codable, Sendable, Equatable {
    var instanceId: String?
    var model: String?
    var effort: String?

    var display: String {
        model ?? instanceId ?? "unknown"
    }
}

/// Lenient representation of an OMB task (`Agent.tasks`). The wire shape is not
/// pinned by the contract, so fields are optional.
struct AgentTaskItem: Decodable, Sendable, Identifiable, Equatable {
    let id: String
    let title: String?
    let label: String?
    let status: String?
    let state: String?
    let at: Double?

    private enum CodingKeys: String, CodingKey {
        case id, threadId, title, label, status, state, at
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let wireID = try? c.decode(String.self, forKey: .id)
        let threadID = try? c.decode(String.self, forKey: .threadId)
        let wireTitle = try? c.decode(String.self, forKey: .title)
        let wireLabel = try? c.decode(String.self, forKey: .label)
        id = wireID ?? threadID ?? wireTitle ?? wireLabel ?? UUID().uuidString
        title = wireTitle
        label = wireLabel
        status = try? c.decodeIfPresent(String.self, forKey: .status)
        state = try? c.decodeIfPresent(String.self, forKey: .state)
        at = try? c.decodeIfPresent(Double.self, forKey: .at)
    }

    var displayTitle: String { title ?? label ?? id }
}

struct Agent: Decodable, Sendable, Identifiable, Equatable {
    let id: String
    var name: String?
    var title: String?
    var description: String?
    var avatarUrl: String?
    var color: String?
    var activity: AgentActivity
    var busy: Bool?
    /// MAUS currently exposes this as a Boolean; older API payloads may use a count.
    /// Normalize both wire formats to the integer consumed by the UI.
    var unread: Int?
    var model: AgentModel?
    var threadId: String?
    var voice: JSONValue?
    var liveVoice: JSONValue?
    var approvalMode: String?
    var notifications: JSONValue?
    var lastInteractionAt: Double?
    var tasks: [AgentTaskItem]?

    private enum CodingKeys: String, CodingKey {
        case id, name, title, description, avatarUrl, color, activity, busy, unread
        case model, threadId, voice, liveVoice, approvalMode, notifications, lastInteractionAt, tasks
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try? c.decodeIfPresent(String.self, forKey: .name)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        description = try? c.decodeIfPresent(String.self, forKey: .description)
        avatarUrl = try? c.decodeIfPresent(String.self, forKey: .avatarUrl)
        color = try? c.decodeIfPresent(String.self, forKey: .color)
        activity = (try? c.decode(AgentActivity.self, forKey: .activity)) ?? .noSignal
        busy = try? c.decodeIfPresent(Bool.self, forKey: .busy)
        if let count = try? c.decode(Int.self, forKey: .unread) {
            unread = count
        } else if let isUnread = try? c.decode(Bool.self, forKey: .unread) {
            unread = isUnread ? 1 : 0
        } else {
            unread = nil
        }
        model = try? c.decodeIfPresent(AgentModel.self, forKey: .model)
        threadId = try? c.decodeIfPresent(String.self, forKey: .threadId)
        voice = try? c.decodeIfPresent(JSONValue.self, forKey: .voice)
        liveVoice = try? c.decodeIfPresent(JSONValue.self, forKey: .liveVoice)
        approvalMode = try? c.decodeIfPresent(String.self, forKey: .approvalMode)
        notifications = try? c.decodeIfPresent(JSONValue.self, forKey: .notifications)
        lastInteractionAt = try? c.decodeIfPresent(Double.self, forKey: .lastInteractionAt)
        tasks = try? c.decodeIfPresent([AgentTaskItem].self, forKey: .tasks)
    }

    var displayName: String { name ?? title ?? id }
    var subtitle: String { title ?? description ?? "" }
}

struct ActivityLogEntry: Decodable, Sendable, Identifiable {
    let id: String
    let at: Double?
    let kind: String?
    let text: String?
    let detail: JSONValue?

    var displayText: String { text ?? detail?.stringValue ?? id }
}

struct AgentDetailResponse: Decodable, Sendable {
    let agent: Agent
    let activity: [ActivityLogEntry]?
    let overview: JSONValue?
}

/// Model catalog — passthrough of OMB `GET /api/instances`. Both levels are
/// decoded leniently since OMB may include extra fields.
struct ModelOption: Decodable, Sendable, Identifiable {
    let id: String?
    let model: String?
    let label: String?
    let effort: String?
    let efforts: [String]?

    static func == (lhs: ModelOption, rhs: ModelOption) -> Bool { lhs.key == rhs.key }
    var key: String { id ?? model ?? label ?? UUID().uuidString }
    var displayName: String { model ?? label ?? id ?? "unknown" }

    var stableID: String { key }
}

struct ModelInstance: Decodable, Sendable, Identifiable {
    let id: String
    let name: String?
    let models: [ModelOption]?

    var displayName: String { name ?? id }
}

// MARK: - Conversations & messages

struct ConversationSummary: Decodable, Sendable, Identifiable, Equatable {
    let threadId: String
    let agentId: String?
    let agentName: String?
    let agentAvatarUrl: String?
    let title: String?
    let updatedAt: Double?
    /// MAUS stores unread as a Boolean, while the UI displays a count.
    var unread: Int?
    let lastMessagePreview: String?

    private enum CodingKeys: String, CodingKey {
        case threadId, agentId, agentName, agentAvatarUrl, title, updatedAt
        case unread, lastMessagePreview, preview
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        threadId = try c.decode(String.self, forKey: .threadId)
        agentId = try? c.decodeIfPresent(String.self, forKey: .agentId)
        agentName = try? c.decodeIfPresent(String.self, forKey: .agentName)
        agentAvatarUrl = try? c.decodeIfPresent(String.self, forKey: .agentAvatarUrl)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        updatedAt = try? c.decodeIfPresent(Double.self, forKey: .updatedAt)
        if let count = try? c.decode(Int.self, forKey: .unread) {
            unread = count
        } else if let isUnread = try? c.decode(Bool.self, forKey: .unread) {
            unread = isUnread ? 1 : 0
        } else {
            unread = nil
        }
        lastMessagePreview = (try? c.decodeIfPresent(String.self, forKey: .lastMessagePreview))
            ?? (try? c.decodeIfPresent(String.self, forKey: .preview))
    }

    var id: String { threadId }
}

struct Attachment: Codable, Sendable, Identifiable, Equatable {
    let kind: String
    let url: String
    let mime: String?
    let name: String?

    var id: String { url }
    var isImage: Bool {
        mime?.hasPrefix("image/") == true || kind == "image"
    }
}

struct OptionCard: Codable, Sendable, Equatable {
    var title: String?
    var subtitle: String?
    var options: [String]?
    var requestId: String?
    var requestType: String?
    var answered: Bool?
    var tool: String?
    var allowKey: String?
}

struct ActivityInfo: Codable, Sendable, Equatable {
    var tool: String?
    var state: String?
    var spoken: String?
}

enum MessageRole: String, Codable, Sendable {
    case user
    case bot

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = MessageRole(rawValue: raw.lowercased()) == .user ? .user : .bot
    }
}

struct Message: Codable, Sendable, Identifiable, Equatable {
    let id: String
    var threadId: String?
    var role: MessageRole
    var kind: String?
    var text: String?
    var attachments: [Attachment]?
    var card: OptionCard?
    var activity: ActivityInfo?
    var at: Double?
    var streaming: Bool?

    init(
        id: String,
        threadId: String? = nil,
        role: MessageRole,
        kind: String? = nil,
        text: String? = nil,
        attachments: [Attachment]? = nil,
        card: OptionCard? = nil,
        activity: ActivityInfo? = nil,
        at: Double? = nil,
        streaming: Bool? = nil
    ) {
        self.id = id
        self.threadId = threadId
        self.role = role
        self.kind = kind
        self.text = text
        self.attachments = attachments
        self.card = card
        self.activity = activity
        self.at = at
        self.streaming = streaming
    }
}

struct MessagesPage: Decodable, Sendable {
    let messages: [Message]
    let hasMore: Bool?
}

struct SendMessageRequest: Encodable, Sendable {
    var text: String
    var sendId: String?
}

struct SendMessageResponse: Decodable, Sendable {
    let ok: Bool?
    let threadId: String?
}

struct CardAnswerRequest: Encodable, Sendable {
    var option: String
}

struct RespondRequest: Encodable, Sendable {
    var messageId: String?
    var text: String
}

struct SearchHit: Decodable, Sendable, Identifiable {
    let threadId: String?
    let messageId: String?
    let title: String?
    let snippet: String?
    let text: String?
    let score: Double?
    let at: Double?
    let agentId: String?
    let agentName: String?

    var id: String { messageId ?? threadId ?? (title ?? UUID().uuidString) }
    var displayText: String { snippet ?? text ?? title ?? "" }
}

struct SearchResponse: Decodable, Sendable {
    let hits: [SearchHit]
}

struct AttachmentUploadResponse: Decodable, Sendable {
    let id: String?
    let url: String
}

// MARK: - Calls

struct TranscriptLine: Codable, Sendable, Identifiable, Equatable, Hashable {
    var role: String?
    var text: String?
    var at: Double?
    var ts: Double?

    init(role: String?, text: String?, at: Double? = nil) {
        self.role = role
        self.text = text
        self.at = at
        self.ts = at
    }

    var id: String { "\(at ?? ts ?? 0)-\(role ?? "?")-\(text ?? "")" }
    var timestamp: Double? { at ?? ts }
    var isUser: Bool { role?.lowercased() == "user" }
}

struct Call: Codable, Sendable, Identifiable, Equatable, Hashable {
    private enum CodingKeys: String, CodingKey { case id, agentId, agentName, agentAvatarUrl, direction, mode, status, startedAt, answeredAt, endedAt, durationSec, endReason, transcript }
    enum Direction: String, Codable, Sendable, CaseIterable {
        case outgoing, incoming
    }
    enum Mode: String, Codable, Sendable, CaseIterable {
        case native, bridge, livekit
    }
    enum Status: String, Codable, Sendable, CaseIterable {
        case ringing, active, ended, missed, declined, failed
    }

    let id: String
    var agentId: String?
    var agentName: String?
    var agentAvatarUrl: String?
    var direction: Direction
    var mode: Mode
    var status: Status
    var startedAt: Double?
    var answeredAt: Double?
    var endedAt: Double?
    var durationSec: Double?
    var endReason: String?
    var transcript: [TranscriptLine]?

    init(
        id: String,
        agentId: String? = nil,
        agentName: String? = nil,
        agentAvatarUrl: String? = nil,
        direction: Direction = .outgoing,
        mode: Mode = .bridge,
        status: Status = .ended,
        startedAt: Double? = nil,
        answeredAt: Double? = nil,
        endedAt: Double? = nil,
        durationSec: Double? = nil,
        endReason: String? = nil,
        transcript: [TranscriptLine]? = nil
    ) {
        self.id = id
        self.agentId = agentId
        self.agentName = agentName
        self.agentAvatarUrl = agentAvatarUrl
        self.direction = direction
        self.mode = mode
        self.status = status
        self.startedAt = startedAt
        self.answeredAt = answeredAt
        self.endedAt = endedAt
        self.durationSec = durationSec
        self.endReason = endReason
        self.transcript = transcript
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        agentId = try? c.decodeIfPresent(String.self, forKey: .agentId) ?? nil
        agentName = try? c.decodeIfPresent(String.self, forKey: .agentName) ?? nil
        agentAvatarUrl = try? c.decodeIfPresent(String.self, forKey: .agentAvatarUrl) ?? nil
        direction = Direction(rawValue: (try? c.decodeIfPresent(String.self, forKey: .direction)) ?? "") ?? .outgoing
        mode = Mode(rawValue: (try? c.decodeIfPresent(String.self, forKey: .mode)) ?? "") ?? .bridge
        status = Status(rawValue: (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "") ?? .ended
        startedAt = try? c.decodeIfPresent(Double.self, forKey: .startedAt) ?? nil
        answeredAt = try? c.decodeIfPresent(Double.self, forKey: .answeredAt) ?? nil
        endedAt = try? c.decodeIfPresent(Double.self, forKey: .endedAt) ?? nil
        durationSec = try? c.decodeIfPresent(Double.self, forKey: .durationSec) ?? nil
        endReason = try? c.decodeIfPresent(String.self, forKey: .endReason) ?? nil
        transcript = try? c.decodeIfPresent([TranscriptLine].self, forKey: .transcript) ?? nil
    }
}

struct LiveKitRoom: Decodable, Sendable {
    let name: String?
    let token: String?
}

struct CreateCallRequest: Encodable, Sendable {
    var agentId: String
    var mode: String?
}

/// `POST /api/calls` returns `{ call, session? }` for native, `{ call }` for
/// bridge, `{ call, room }` for livekit. Decoded tolerantly (falls back to a
/// bare Call payload).
struct CreateCallResponse: Decodable, Sendable {
    private enum CodingKeys: String, CodingKey { case call, session, room }
    let call: Call
    let session: JSONValue?
    let room: LiveKitRoom?

    init(from decoder: Decoder) throws {
        if let outer = try? decoder.container(keyedBy: CodingKeys.self),
           let call = try? outer.decode(Call.self, forKey: .call) {
            self.call = call
            session = try? outer.decodeIfPresent(JSONValue.self, forKey: .session) ?? nil
            room = try? outer.decodeIfPresent(LiveKitRoom.self, forKey: .room) ?? nil
        } else {
            self.call = try Call(from: decoder)
            session = nil
            room = nil
        }
    }
}

/// `POST /api/calls/:id/answer` returns Call (+ native `session`).
struct AnswerCallResponse: Decodable, Sendable {
    private enum CodingKeys: String, CodingKey { case call, session }
    let call: Call
    let session: JSONValue?

    init(from decoder: Decoder) throws {
        if let outer = try? decoder.container(keyedBy: CodingKeys.self),
           let call = try? outer.decode(Call.self, forKey: .call) {
            self.call = call
            session = try? outer.decodeIfPresent(JSONValue.self, forKey: .session) ?? nil
        } else {
            self.call = try Call(from: decoder)
            session = nil
        }
    }
}

struct EndCallRequest: Encodable, Sendable {
    var reason: String?
}

struct QuietHours: Codable, Sendable, Equatable {
    var start: String
    var end: String
}

struct RetryPolicy: Codable, Sendable, Equatable {
    var maxAttempts: Int?
    var backoffMin: Int?
}

struct CallSettingsRequest: Codable, Sendable, Equatable {
    var allowed: Bool?
    var quietHours: QuietHours?
    var maxDurationSec: Int?
    var modes: [String]?
    var retry: RetryPolicy?
}

// MARK: - Voice configuration

struct SttConfig: Decodable, Sendable {
    let provider: String?
    let configured: Bool?
}

struct TtsVoice: Decodable, Sendable, Identifiable {
    let id: String
    let name: String?
}

struct TtsConfig: Decodable, Sendable {
    let provider: String?
    let configured: Bool?
    let voices: [TtsVoice]?
}

struct VoiceConfig: Decodable, Sendable {
    private enum CodingKeys: String, CodingKey { case mode, stt, tts, livekit }
    enum CallMode: String, Codable, Sendable, CaseIterable {
        case native, bridge, livekit
    }
    let mode: CallMode?
    let stt: SttConfig?
    let tts: TtsConfig?
    let livekit: JSONValue?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? c.decodeIfPresent(String.self, forKey: .mode)) ?? nil
        mode = raw.flatMap(CallMode.init(rawValue:))
        stt = try? c.decodeIfPresent(SttConfig.self, forKey: .stt) ?? nil
        tts = try? c.decodeIfPresent(TtsConfig.self, forKey: .tts) ?? nil
        livekit = try? c.decodeIfPresent(JSONValue.self, forKey: .livekit) ?? nil
    }
}

struct UpdateVoiceConfigRequest: Encodable, Sendable {
    var mode: String?
    var ttsProvider: String?
    var sttProvider: String?
    var language: String?
}

struct TtsPreviewRequest: Encodable, Sendable {
    var voiceId: String?
    var text: String
}

struct TtsPreviewResponse: Decodable, Sendable {
    let audioUrl: String?
}

// MARK: - Notifications & push

struct NotificationItem: Decodable, Sendable, Identifiable, Equatable {
    let id: String
    let kind: String?
    let title: String?
    let body: String?
    let threadId: String?
    let agentId: String?
    let read: Bool?
    let createdAt: Double?
}

struct MarkNotificationsReadRequest: Encodable, Sendable {
    var ids: [String]?
}

struct RegisteredFlag: Decodable, Sendable {
    let registered: Bool?
}

struct ConfiguredFlag: Decodable, Sendable {
    let configured: Bool?
}

struct PushStatus: Decodable, Sendable {
    let alert: RegisteredFlag?
    let voip: RegisteredFlag?
    let apns: ConfiguredFlag?
}

// MARK: - Welcome probes

struct ServerProbe: Sendable {
    let reachable: Bool
    let serverName: String?
    let detail: String?
}

// MARK: - Security

/// GET /api/security/overview — the contract does not pin the field names, so
/// plausible spellings are probed and everything unknown stays nil.
struct SecurityOverview: Decodable, Sendable {
    let activeSessions: Int?
    let failedLogins: Int?
    let lastFailedLoginAt: Double?

    private enum Keys: String, CodingKey {
        case activeSessions, sessions, devices
        case failedLogins, failedLoginCount, failedLoginsCount
        case lastFailedLoginAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        activeSessions = Self.int(c, .activeSessions)
            ?? Self.int(c, .sessions)
            ?? Self.arrayCount(c, .devices)
        failedLogins = Self.int(c, .failedLogins)
            ?? Self.int(c, .failedLoginCount)
            ?? Self.int(c, .failedLoginsCount)
        lastFailedLoginAt = Self.double(c, .lastFailedLoginAt)
    }

    private static func int(_ c: KeyedDecodingContainer<Keys>, _ key: Keys) -> Int? {
        (try? c.decodeIfPresent(Int.self, forKey: key)) ?? nil
    }

    private static func double(_ c: KeyedDecodingContainer<Keys>, _ key: Keys) -> Double? {
        (try? c.decodeIfPresent(Double.self, forKey: key)) ?? nil
    }

    private static func arrayCount(_ c: KeyedDecodingContainer<Keys>, _ key: Keys) -> Int? {
        guard let array = try? c.decodeIfPresent([JSONValue].self, forKey: key) else { return nil }
        return array.count
    }
}
