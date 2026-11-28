import SwiftUI

/// Notification kinds accepted by `POST /api/devices/me/push`.
enum PushKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case approval
    case question
    case done
    case call

    var id: String { rawValue }

    var title: String {
        switch self {
        case .approval: return "Approvals"
        case .question: return "Questions"
        case .done: return "Task results"
        case .call: return "Calls"
        }
    }

    var icon: String {
        switch self {
        case .approval: return "checkmark.shield"
        case .question: return "questionmark.circle"
        case .done: return "checkmark.circle"
        case .call: return "phone.fill"
        }
    }
}

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String { rawValue.capitalized }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// UserDefaults-backed preferences. Only NON-sensitive values are stored here
/// (appearance, push kinds, WS sequence cursor, per-agent call-settings drafts).
/// Tokens live in KeychainStore.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults: UserDefaults

    @Published var appearance: AppearanceMode {
        didSet { defaults.set(appearance.rawValue, forKey: "maus.appearance") }
    }

    /// Opt-in switch used by the Welcome flow to permit plain http:// servers
    /// (local network debugging). Default keeps https.
    @Published var allowInsecureHTTP: Bool {
        didSet { defaults.set(allowInsecureHTTP, forKey: "maus.allowInsecureHTTP") }
    }

    @Published var notificationKinds: Set<PushKind> {
        didSet {
            let raw = notificationKinds.map(\.rawValue)
            defaults.set(raw, forKey: "maus.notificationKinds")
        }
    }

    /// Last WebSocket sequence number seen. Used to resume the frame stream
    /// after reconnects (server replays its 1024-entry ring buffer).
    @Published var lastSeq: Int64 {
        didSet { defaults.set(lastSeq, forKey: "maus.lastSeq") }
    }

    /// Per-agent call-settings drafts (agentId → JSON) so the settings sheet
    /// can pre-fill values across launches. The API has no GET for call
    /// settings, so this is a local mirror of what this device last saved.
    @Published private(set) var callSettingDrafts: [String: String] {
        didSet { defaults.set(callSettingDrafts, forKey: "maus.callSettingDrafts") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appearance = AppearanceMode(rawValue: defaults.string(forKey: "maus.appearance") ?? "") ?? .system
        allowInsecureHTTP = defaults.bool(forKey: "maus.allowInsecureHTTP")
        let savedKinds = (defaults.stringArray(forKey: "maus.notificationKinds") ?? []).compactMap(PushKind.init(rawValue:))
        notificationKinds = savedKinds.isEmpty ? Set(PushKind.allCases) : Set(savedKinds)
        lastSeq = Int64(defaults.double(forKey: "maus.lastSeq"))
        callSettingDrafts = defaults.dictionary(forKey: "maus.callSettingDrafts") as? [String: String] ?? [:]
    }

    func draft(for agentId: String) -> CallSettingsRequest? {
        guard let json = callSettingDrafts[agentId], let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(CallSettingsRequest.self, from: data)
    }

    func saveDraft(_ request: CallSettingsRequest?, for agentId: String) {
        guard let request, let data = try? JSONEncoder().encode(request) else {
            callSettingDrafts.removeValue(forKey: agentId)
            return
        }
        callSettingDrafts[agentId] = String(data: data, encoding: .utf8)
    }
}
