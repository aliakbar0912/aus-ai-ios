import SwiftUI

/// Home dashboard: welcome header, server status, agent stats, quick actions,
/// recent conversations and calls. All values come from GET /api/overview.
struct HomeView: View {
    @EnvironmentObject private var app: AppStateStore

    @State private var showNotifications = false
    @State private var chatPickerPresented = false
    @State private var callPickerPresented = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                welcomeHeader

                if app.overview == nil && app.overviewError != nil {
                    ErrorState(
                        title: "Server unreachable",
                        message: app.overviewError ?? "Could not load the overview.",
                        retry: { Task { await app.loadOverview() } }
                    )
                    .cardStyle()
                } else if app.overview == nil {
                    HStack {
                        Spacer()
                        ProgressView().tint(Theme.accent)
                        Spacer()
                    }
                    .padding(.vertical, 60)
                } else {
                    if let status = app.serverStatus {
                        ServerStatusCard(status: status, connection: app.connection)
                    }
                    statsRow
                    QuickActions(onNewChat: { chatPickerPresented = true },
                                 onStartCall: { callPickerPresented = true })
                    RecentConversations(conversations: app.conversations)
                    RecentCalls(calls: app.calls)
                }
            }
            .padding(16)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                // Reserve space so the bell stays right-aligned.
                EmptyView()
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showNotifications = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "bell")
                            .font(.system(size: 15, weight: .semibold))
                        if app.unreadNotificationCount > 0 {
                            Circle()
                                .fill(Theme.danger)
                                .frame(width: 8, height: 8)
                                .offset(x: 4, y: -3)
                        }
                    }
                    .foregroundStyle(Theme.textPrimary)
                }
            }
        }
        .refreshable {
            await app.loadOverview()
        }
        .sheet(isPresented: $showNotifications) {
            NotificationSheet()
        }
        .sheet(isPresented: $chatPickerPresented) {
            AgentPickerSheet(title: "New chat", icon: "bubble.left.fill") { agent in
                chatPickerPresented = false
                app.openThread(agent: agent)
            }
        }
        .sheet(isPresented: $callPickerPresented) {
            AgentPickerSheet(title: "Start call", icon: "phone.fill") { agent in
                callPickerPresented = false
                Task {
                    do {
                        try await app.startCall(agent: agent)
                    } catch {
                        app.pushBanner(BannerData(title: "Call failed", message: error.localizedDescription, tone: .danger, threadId: nil))
                    }
                }
            }
        }
        .task {
            if app.overview == nil {
                await app.loadOverview()
            }
        }
    }

    private var welcomeHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(greeting)
                .font(Theme.body(13))
                .foregroundStyle(Theme.textSecondary)
            HStack(spacing: 8) {
                Text(app.session?.server?.name ?? "MAUS AI")
                    .font(Theme.heading(26))
                    .foregroundStyle(Theme.textPrimary)
                StatusDot(status: connectionStatus)
            }
            Text(connectionCaption)
                .font(Theme.caption())
                .foregroundStyle(connectionStatus == .online ? Theme.accent : Theme.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return "Good morning"
        case 12..<18: return "Good afternoon"
        default: return "Good evening"
        }
    }

    private var connectionStatus: StatusDot.Status {
        switch app.connection {
        case .connected: return app.serverStatus?.omb?.connected == false ? .warning : .online
        case .connecting, .reconnecting: return .warning
        case .idle, .closed: return app.overviewError != nil ? .offline : .warning
        }
    }

    private var connectionCaption: String {
        switch app.connection {
        case .connected:
            return app.serverStatus?.omb?.connected == true
                ? "Live · OpenMausBot connected"
                : "Live · OpenMausBot disconnected"
        case .connecting: return "Connecting…"
        case .reconnecting: return "Reconnecting…"
        case .idle: return "Not connected"
        case .closed: return "Offline"
        }
    }

    private var statsRow: some View {
        HStack(spacing: 12) {
            AgentStatCard(
                icon: "person.2.fill",
                value: "\(app.overview?.agents?.total ?? app.agents.count)",
                label: "Agents",
                detail: "\(app.overview?.agents?.online ?? 0) online",
                tint: Theme.accent
            )
            AgentStatCard(
                icon: "checklist",
                value: "\(app.overview?.tasks?.active ?? 0)",
                label: "Active tasks",
                detail: "running now",
                tint: Theme.amber
            )
        }
    }
}

// MARK: - Recent conversations

struct RecentConversations: View {
    @EnvironmentObject private var app: AppStateStore
    let conversations: [ConversationSummary]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Recent conversations")
            if conversations.isEmpty {
                EmptyState(icon: "bubble.left.and.bubble.right", title: "No conversations yet", message: "Start a chat from an agent card or quick action.")
                    .cardStyle()
            } else {
                VStack(spacing: 8) {
                    ForEach(conversations.prefix(5)) { conversation in
                        NavigationLink(value: conversation.threadId) {
                            ConversationRow(conversation: conversation)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if conversations.count > 5 {
                    NavigationLink {
                        ConversationsListView()
                    } label: {
                        Text("See all conversations")
                            .font(Theme.body(13, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                    }
                    .padding(.top, 2)
                }
            }
        }
        .navigationDestination(for: String.self) { threadId in
            if let summary = conversations.first(where: { $0.threadId == threadId }) {
                ConversationView(summary: summary)
            } else {
                ConversationView(threadId: threadId, agentName: "Conversation")
            }
        }
    }
}

struct ConversationRow: View {
    let conversation: ConversationSummary

    var body: some View {
        HStack(spacing: 12) {
            Avatar(
                url: conversation.agentAvatarUrl,
                name: conversation.agentName,
                size: 40
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(conversation.title ?? conversation.agentName ?? "Conversation")
                    .font(Theme.body(14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Text(conversation.lastMessagePreview ?? "—")
                    .font(Theme.body(12))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(Fmt.relative(conversation.updatedAt))
                    .font(Theme.caption())
                    .foregroundStyle(Theme.textTertiary)
                if let unread = conversation.unread, unread > 0 {
                    Text("\(unread)")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.accent, in: Capsule())
                }
            }
        }
        .padding(14)
        .cardStyle()
    }
}

// MARK: - Recent calls

struct RecentCalls: View {
    @EnvironmentObject private var app: AppStateStore
    let calls: [Call]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Recent calls")
            if calls.isEmpty {
                EmptyState(icon: "phone", title: "No calls yet", message: "Voice-call an agent from its card or the quick action above.")
                    .cardStyle()
            } else {
                VStack(spacing: 8) {
                    ForEach(calls.prefix(5)) { call in
                        NavigationLink {
                            CallDetailView(callId: call.id)
                        } label: {
                            CallRow(call: call)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}
