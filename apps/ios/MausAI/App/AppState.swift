import Combine
import Foundation
import SwiftUI
import UserNotifications

// MARK: - Shared UI models

struct BannerData: Identifiable, Equatable {
    enum Tone { case info, success, warning, danger }

    let id = UUID()
    let title: String
    let message: String?
    let tone: Tone
    let threadId: String?
}

struct ChatRequest: Identifiable {
    let id = UUID()
    let threadId: String
    let agentId: String?
    let agentName: String
    let avatarUrl: String?
    let colorHex: String?
}

struct ActivityEntryItem: Identifiable, Equatable {
    enum Kind: String {
        case message, notify, approval, question, screen, call, config, routine
    }

    let id = UUID()
    let at: Double
    let kind: Kind
    let title: String
    let detail: String?
    let threadId: String?
    let messageId: String?
    let options: [String]?
    var answered: Bool
    var outcome: String?

    init(
        at: Double,
        kind: Kind,
        title: String,
        detail: String?,
        threadId: String?,
        messageId: String?,
        options: [String]?,
        answered: Bool = false,
        outcome: String? = nil
    ) {
        self.at = at
        self.kind = kind
        self.title = title
        self.detail = detail
        self.threadId = threadId
        self.messageId = messageId
        self.options = options
        self.answered = answered
        self.outcome = outcome
    }
}

/// Chat stream events forwarded from WS `omb` frames to the open ConversationView.
enum ChatEvent {
    case patch(threadId: String, itemId: String, chunk: String)
    case settled(threadId: String, message: Message, itemId: String?)
}

// MARK: - AppStateStore

/// Root observable store: auth state, caches for every tab, WS frame routing,
/// push registration and call orchestration wiring. All UI is @MainActor.
@MainActor
final class AppStateStore: ObservableObject {
    enum Phase { case booting, welcome, main }

    @Published private(set) var phase: Phase = .booting
    @Published private(set) var api: APIClient?
    @Published var session: SessionResponse?
    @Published var overview: OverviewResponse?
    @Published var agents: [Agent] = []
    @Published var conversations: [ConversationSummary] = []
    @Published var calls: [Call] = []
    @Published var notifications: [NotificationItem] = []
    @Published var voiceConfig: VoiceConfig?
    @Published var serverStatus: ServerStatus?
    @Published var connection: WebSocketClient.State = .idle
    @Published var overviewError: String?
    @Published var activeBanner: BannerData?
    @Published var activity: [ActivityEntryItem] = []
    @Published var chatRequest: ChatRequest?
    @Published var focusedThreadId: String?

    let chatEvents = PassthroughSubject<ChatEvent, Never>()
    let ws = WebSocketClient()
    let callKit = CallKitManager()
    let callCenter: CallCenter
    let settings = AppSettings.shared

    private var bannerDismissTask: Task<Void, Never>?
    private var agentsReloadTask: Task<Void, Never>?
    private var overviewReloadTask: Task<Void, Never>?

    init() {
        callCenter = CallCenter(callKit: callKit)
        callCenter.appState = self
        CallCenterPushBridge.center = callCenter
        wireManagers()
    }

    private func wireManagers() {
        ws.onFrame = { [weak self] frame in
            Task { @MainActor in
                self?.handleFrame(frame)
            }
        }
        ws.onState = { [weak self] state in
            Task { @MainActor in
                self?.connection = state
            }
        }
        ws.tokenProvider = { [weak self] in
            await self?.api?.currentAccessToken()
        }
        ws.lastSeqPersistence = { seq in
            Task { @MainActor in
                AppSettings.shared.lastSeq = seq
            }
        }

        PushManager.shared.syncClosure = { [weak self] in
            await self?.syncPushRegistration()
        }
        PushManager.shared.openHandler = { [weak self] userInfo in
            Task { @MainActor in
                self?.handleNotificationTap(userInfo: userInfo)
            }
        }
        VoIPManager.shared.onVoipToken = { [weak self] _ in
            Task { @MainActor in
                await self?.syncPushRegistration()
            }
        }
    }

    // MARK: - Boot / sign-in / sign-out

    func boot() async {
        guard phase == .booting else { return }
        if let baseURLString = KeychainStore.string(for: .serverURL),
           let baseURL = URL(string: baseURLString),
           let access = KeychainStore.string(for: .accessToken),
           let refresh = KeychainStore.string(for: .refreshToken) {
            let client = APIClient(baseURL: baseURL, accessToken: access, refreshToken: refresh)
            api = client
            do {
                session = try await client.session()
                phase = .main
                await enterMain()
            } catch {
                if error.isAPIAuthFailure {
                    await client.clearTokens()
                    KeychainStore.removeAll()
                    phase = .welcome
                } else {
                    // Credentials exist but the server is unreachable: enter the
                    // app anyway; screens will show offline/error states.
                    phase = .main
                    await enterMain()
                }
            }
        } else {
            phase = .welcome
        }
    }

    /// Called by WelcomeView after claim/login/bootstrap succeeded.
    func adoptClient(_ client: APIClient, device: DeviceInfo?) async {
        api = client
        if let device {
            KeychainStore.set(device.id, for: .deviceID)
            KeychainStore.set(device.pairingTag ?? "", for: .pairingTag)
        }
        phase = .main
        await enterMain()
        await enablePush()
    }

    func signOut() async {
        if let refresh = KeychainStore.string(for: .refreshToken) {
            try? await api?.logout(refreshToken: refresh)
        }
        ws.disconnect()
        callCenter.teardownAll()
        await api?.clearTokens()
        KeychainStore.removeAll()
        session = nil
        overview = nil
        agents = []
        conversations = []
        calls = []
        notifications = []
        voiceConfig = nil
        serverStatus = nil
        activity = []
        focusedThreadId = nil
        chatRequest = nil
        connection = .idle
        phase = .welcome
    }

    private func enterMain() async {
        AuthImagePipeline.api = api
        callCenter.api = api
        callCenter.webSocket = ws
        await connectSocket()
        async let s: Void = refreshSession()
        async let o: Void = loadOverview()
        async let a: Void = loadAgents()
        async let v: Void = loadVoiceConfig()
        _ = await (s, o, a, v)
    }

    func connectSocket() async {
        guard let api else { return }
        let url = await api.webSocketURL
        guard let url else { return }
        ws.connect(to: url, initialSeq: settings.lastSeq)
    }

    // MARK: - Loaders

    func refreshSession() async {
        guard let api else { return }
        session = try? await api.session()
    }

    func loadOverview() async {
        guard let api else { return }
        do {
            let data = try await api.overview()
            overview = data
            overviewError = nil
            if let status = data.server { serverStatus = status }
            if let items = data.notifications { mergeNotifications(items) }
            if let recent = data.recentConversations { conversations = recent }
            if let recent = data.recentCalls {
                for call in recent { upsertCall(call) }
            }
        } catch {
            overviewError = error.localizedDescription
        }
    }

    func loadAgents() async {
        guard let api else { return }
        do {
            agents = try await api.agents()
        } catch {
            // Keep the cache; surface only when there is nothing to show.
            if agents.isEmpty {
                pushBanner(BannerData(title: "Could not load agents", message: error.localizedDescription, tone: .danger, threadId: nil))
            }
        }
    }

    func loadConversations() async {
        guard let api else { return }
        if let items = try? await api.conversations() {
            if !items.isEmpty || conversations.isEmpty {
                conversations = items
            }
        }
    }

    func loadCalls() async {
        guard let api else { return }
        if let items = try? await api.calls(limit: 50) {
            for call in items { upsertCall(call) }
        }
    }

    func loadNotifications() async {
        guard let api else { return }
        if let items = try? await api.notifications(limit: 50) {
            mergeNotifications(items)
        }
    }

    func loadVoiceConfig() async {
        guard let api else { return }
        voiceConfig = try? await api.voiceConfig()
    }

    private func scheduleOverviewRefresh() {
        overviewReloadTask?.cancel()
        overviewReloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled else { return }
            await self.loadOverview()
        }
    }

    private func scheduleAgentsReload() {
        agentsReloadTask?.cancel()
        agentsReloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, !Task.isCancelled else { return }
            await self.loadAgents()
        }
    }

    // MARK: - WebSocket frame routing

    func handleFrame(_ frame: MausSocketFrame) {
        switch frame {
        case .hello:
            connection = .connected
            Task { [weak self] in
                await self?.loadOverview()
            }
        case .presence(_, let status):
            serverStatus = status
            overview = overview.map { current in
                OverviewResponse(
                    server: status,
                    agents: current.agents,
                    tasks: current.tasks,
                    recentConversations: current.recentConversations,
                    recentCalls: current.recentCalls,
                    notifications: current.notifications
                )
            }
        case .omb(_, let ombFrame):
            handleOmb(ombFrame)
        case .call(_, let call):
            callCenter.handleCallFrame(call)
            upsertCall(call)
            scheduleOverviewRefresh()
        case .callTranscript(_, let callId, let role, let text):
            callCenter.handleTranscript(callId: callId, role: role, text: text)
        case .callAudio(_, let callId, let data):
            callCenter.routeAudio(callId: callId, data: data)
        case .notification(_, let item):
            // Live notification fan-out from the server (works without any
            // APNs credentials — the WS connection carries the frame).
            mergeNotifications([item])
            handleNotificationFrame(item)
        case .pong:
            break
        }
    }

    /// Surfaces a live notification the same way chat notify frames are
    /// surfaced: in-app banner while the app is active, local notification
    /// while backgrounded (UNUserNotificationCenter needs no Apple API key).
    /// Call notifications only merge — the `call` frame drives CallKit + the
    /// incoming-call UI, so an extra banner would duplicate it.
    private func handleNotificationFrame(_ item: NotificationItem) {
        guard item.kind?.lowercased() != "call" else { return }
        let title = item.title ?? "Notification"
        let body = item.body ?? ""
        let threadId = item.threadId
        if UIApplication.shared.applicationState == .active {
            pushBanner(BannerData(title: title, message: body, tone: .info, threadId: threadId))
        } else {
            PushManager.shared.scheduleLocalNotification(
                title: title,
                body: body,
                userInfo: ["threadId": threadId ?? "", "kind": item.kind ?? "", "notificationId": item.id]
            )
        }
    }

    private func handleOmb(_ frame: OmbFrame) {
        switch frame.type {
        case "message.patch":
            guard let threadId = frame.threadId, let chunk = frame.patchChunk, !chunk.isEmpty else { break }
            chatEvents.send(.patch(threadId: threadId, itemId: frame.patchItemId ?? "unknown", chunk: chunk))
            bumpAgentInteraction(threadId: threadId, agentId: frame.agentKey, countUnread: false)
            scheduleOverviewRefresh()

        case "message":
            guard let threadId = frame.threadId else { break }
            let message: Message
            let itemId: String?
            if let embedded = frame.message {
                message = embedded
                itemId = frame.itemId ?? embedded.id
            } else {
                let id = frame.itemId ?? frame.id ?? UUID().uuidString
                message = Message(
                    id: id,
                    threadId: threadId,
                    role: .bot,
                    kind: "message",
                    text: frame.text,
                    card: frame.card,
                    at: frame.at ?? now(),
                    streaming: false
                )
                itemId = id
            }
            chatEvents.send(.settled(threadId: threadId, message: message, itemId: itemId))
            bumpAgentInteraction(threadId: threadId, agentId: frame.agentKey, countUnread: threadId != focusedThreadId)
            scheduleOverviewRefresh()

            // Feed the Activity timeline from bot messages (card-only frames
            // are skipped — those surface through `notify`).
            let preview = (message.text ?? frame.text ?? "")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
            if !preview.isEmpty {
                addActivity(entry: ActivityEntryItem(
                    at: message.at ?? frame.at ?? now(),
                    kind: .message,
                    title: String(preview.prefix(90)),
                    detail: nil,
                    threadId: threadId,
                    messageId: message.id,
                    options: nil
                ))
            }

        case "bot":
            scheduleAgentsReload()

        case "notify":
            handleNotify(frame)

        case "live.call":
            if let call = frame.call {
                callCenter.handleCallFrame(call)
                upsertCall(call)
                // Landmark call states join the Activity timeline (ringing
                // deltas are deliberately noisy and skipped).
                if call.status == .active || call.status == .ended || call.status == .missed {
                    addActivity(entry: ActivityEntryItem(
                        at: call.startedAt ?? frame.at ?? now(),
                        kind: .call,
                        title: "\(call.agentName ?? "Agent") · \(call.status.rawValue)",
                        detail: nil,
                        threadId: nil,
                        messageId: nil,
                        options: nil
                    ))
                }
            } else {
                let payload = frame.payload ?? JSONValue.object([:])
                callCenter.handleLiveCallFrame(callId: frame.itemId ?? frame.id, payload: payload)
            }

        case "screen":
            addActivity(entry: ActivityEntryItem(
                at: frame.at ?? now(),
                kind: .screen,
                title: frame.title ?? "Screen activity",
                detail: frame.body,
                threadId: frame.threadId,
                messageId: frame.messageId,
                options: frame.options
            ))

        case "config":
            addActivity(entry: ActivityEntryItem(
                at: frame.at ?? now(),
                kind: .config,
                title: frame.title ?? "Configuration updated",
                detail: frame.body,
                threadId: frame.threadId,
                messageId: nil,
                options: nil
            ))

        case "routine":
            addActivity(entry: ActivityEntryItem(
                at: frame.at ?? now(),
                kind: .routine,
                title: frame.title ?? "Routine event",
                detail: frame.body,
                threadId: frame.threadId,
                messageId: nil,
                options: nil
            ))

        default:
            break
        }
    }

    private func handleNotify(_ frame: OmbFrame) {
        let payload = frame.payload
        let title = frame.title ?? payload?["title"]?.stringValue ?? "MAUS"
        let body = frame.body ?? payload?["body"]?.stringValue
        let threadId = frame.threadId ?? payload?["threadId"]?.stringValue
        let messageId = frame.messageId ?? payload?["messageId"]?.stringValue
        let options = frame.options ?? payload?["options"]?.arrayValue?.compactMap(\.stringValue)
        let kindRaw = frame.kind ?? payload?["kind"]?.stringValue ?? "notify"
        let createdAt = frame.at ?? now()

        let item = NotificationItem(
            id: "ws-\(UUID().uuidString)",
            kind: kindRaw,
            title: title,
            body: body,
            threadId: threadId,
            agentId: frame.agentKey,
            read: false,
            createdAt: createdAt
        )
        mergeNotifications([item])

        let entryKind: ActivityEntryItem.Kind = {
            switch kindRaw {
            case "approval": return .approval
            case "question": return .question
            case "call": return .call
            case "done": return .notify
            default: return .notify
            }
        }()
        addActivity(entry: ActivityEntryItem(
            at: createdAt,
            kind: entryKind,
            title: title,
            detail: body,
            threadId: threadId,
            messageId: messageId,
            options: options
        ))

        let isActive = UIApplication.shared.applicationState == .active
        if isActive {
            pushBanner(BannerData(title: title, message: body, tone: .info, threadId: threadId))
        } else {
            PushManager.shared.scheduleLocalNotification(
                title: title,
                body: body,
                userInfo: ["threadId": threadId ?? "", "kind": kindRaw]
            )
        }
        scheduleOverviewRefresh()
    }

    /// Unread / last-interaction bookkeeping on the agents cache.
    private func bumpAgentInteraction(threadId: String, agentId: String?, countUnread: Bool) {
        guard !agents.isEmpty else { return }
        let resolvedAgentId = agentId ?? conversations.first { $0.threadId == threadId }?.agentId
        guard let resolvedAgentId else { return }
        if let index = agents.firstIndex(where: { $0.id == resolvedAgentId }) {
            agents[index].lastInteractionAt = now()
            if countUnread {
                agents[index].unread = (agents[index].unread ?? 0) + 1
            }
        }
    }

    // MARK: - Activity feed

    func addActivity(entry: ActivityEntryItem) {
        activity.insert(entry, at: 0)
        if activity.count > 200 {
            activity.removeLast(activity.count - 200)
        }
    }

    func seedActivityFromNotifications() {
        guard activity.isEmpty else { return }
        let entries = notifications.prefix(40).map { item -> ActivityEntryItem in
            let kind: ActivityEntryItem.Kind = {
                switch item.kind {
                case "approval": return .approval
                case "question": return .question
                case "call": return .call
                default: return .notify
                }
            }()
            return ActivityEntryItem(
                at: item.createdAt ?? now(),
                kind: kind,
                title: item.title ?? "Notification",
                detail: item.body,
                threadId: item.threadId,
                messageId: nil,
                options: nil,
                answered: item.read ?? false
            )
        }
        activity.append(contentsOf: entries)
        activity.sort { $0.at > $1.at }
    }

    /// Allow/Deny on approval activity entries.
    func answerActivityCard(entry: ActivityEntryItem, option: String) async {
        guard let threadId = entry.threadId, let messageId = entry.messageId else { return }
        do {
            try await api?.answerCard(threadId: threadId, messageId: messageId, option: option)
            markActivityAnswered(id: entry.id.uuidString, outcome: option)
            Haptics.success()
        } catch {
            pushBanner(BannerData(title: "Answer failed", message: error.localizedDescription, tone: .danger, threadId: nil))
        }
    }

    func markActivityAnswered(id: String, outcome: String) {
        if let index = activity.firstIndex(where: { $0.id.uuidString == id }) {
            activity[index].answered = true
            activity[index].outcome = outcome
        }
    }

    // MARK: - Calls cache

    func upsertCall(_ call: Call) {
        if let index = calls.firstIndex(where: { $0.id == call.id }) {
            var merged = call
            if merged.transcript == nil, let existing = calls[index].transcript {
                merged.transcript = existing
            }
            calls[index] = merged
        } else {
            calls.insert(call, at: 0)
        }
    }

    func appendCallTranscript(callId: String, role: String, text: String) {
        guard let index = calls.firstIndex(where: { $0.id == callId }) else { return }
        let line = TranscriptLine(role: role, text: text, at: now())
        if calls[index].transcript == nil {
            calls[index].transcript = []
        }
        calls[index].transcript?.append(line)
    }

    // MARK: - Notifications cache

    var unreadNotificationCount: Int {
        notifications.filter { ($0.read ?? false) == false }.count
    }

    private func mergeNotifications(_ items: [NotificationItem]) {
        var byId = Dictionary(uniqueKeysWithValues: notifications.map { ($0.id, $0) })
        for item in items {
            byId[item.id] = item
        }
        notifications = byId.values.sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
    }

    func markAllNotificationsRead() async {
        let unreadIds = notifications.filter { ($0.read ?? false) == false }.map(\.id)
        do {
            try await api?.markNotificationsRead(ids: unreadIds.isEmpty ? nil : unreadIds)
            notifications = notifications.map { item in
                NotificationItem(
                    id: item.id, kind: item.kind, title: item.title, body: item.body,
                    threadId: item.threadId, agentId: item.agentId, read: true, createdAt: item.createdAt
                )
            }
        } catch {
            pushBanner(BannerData(title: "Could not mark read", message: error.localizedDescription, tone: .danger, threadId: nil))
        }
    }

    // MARK: - Navigation helpers

    func openThread(summary: ConversationSummary) {
        chatRequest = ChatRequest(
            threadId: summary.threadId,
            agentId: summary.agentId,
            agentName: summary.agentName ?? "Agent",
            avatarUrl: summary.agentAvatarUrl,
            colorHex: nil
        )
    }

    func openThread(agent: Agent) {
        guard let threadId = agent.threadId, !threadId.isEmpty else {
            pushBanner(BannerData(title: "No conversation thread", message: "This agent has no thread yet.", tone: .warning, threadId: nil))
            return
        }
        chatRequest = ChatRequest(
            threadId: threadId,
            agentId: agent.id,
            agentName: agent.displayName,
            avatarUrl: agent.avatarUrl,
            colorHex: agent.color
        )
    }

    func openThread(threadId: String, agentName: String) {
        chatRequest = ChatRequest(threadId: threadId, agentId: nil, agentName: agentName, avatarUrl: nil, colorHex: nil)
    }

    func setFocusedThread(_ threadId: String?) {
        focusedThreadId = threadId
    }

    func markAgentRead(agentId: String) async {
        do {
            try await api?.markAgentRead(id: agentId)
            if let index = agents.firstIndex(where: { $0.id == agentId }) {
                agents[index].unread = 0
            }
        } catch {
            // Non-fatal.
        }
    }

    func handleNotificationTap(userInfo: [String: Any]) {
        guard let threadId = userInfo["threadId"] as? String, !threadId.isEmpty else { return }
        openThread(threadId: threadId, agentName: (userInfo["kind"] as? String).map { "MAUS \($0)" } ?? "MAUS")
    }

    // MARK: - Banner

    func pushBanner(_ banner: BannerData) {
        withAnimation(.spring(duration: 0.35)) {
            activeBanner = banner
        }
        bannerDismissTask?.cancel()
        bannerDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self.activeBanner = nil
            }
        }
    }

    func dismissBanner() {
        bannerDismissTask?.cancel()
        withAnimation(.easeOut(duration: 0.25)) {
            activeBanner = nil
        }
    }

    // MARK: - Push registration

    func enablePush() async {
        let granted = await PushManager.shared.requestAuthorizationAndRegister()
        if granted {
            await syncPushRegistration()
        }
    }

    func syncPushRegistration() async {
        guard let api else { return }
        guard await api.isAuthenticated else { return }
        guard let token = PushManager.shared.apnsToken, !token.isEmpty else { return }
        let request = PushRegistrationRequest(
            token: token,
            environment: PushManager.apnsEnvironment,
            voipToken: PushManager.shared.voipToken,
            kinds: settings.notificationKinds.map(\.rawValue).sorted()
        )
        try? await api.registerPush(request)
    }

    // MARK: - Quick actions

    func startCall(agent: Agent) async throws {
        try await callCenter.startOutgoing(agent: agent, mode: voiceConfig?.mode)
    }

    private func now() -> Double {
        Date().timeIntervalSince1970 * 1000
    }
}

// MARK: - OmbFrame helpers

extension OmbFrame {
    /// Options list carried on approval/question notify frames (when present).
    var options: [String]? {
        if let direct = payload?["options"]?.arrayValue?.compactMap(\.stringValue), !direct.isEmpty {
            return direct
        }
        if let card = card, let cardOptions = card.options, !cardOptions.isEmpty {
            return cardOptions
        }
        return nil
    }
}
