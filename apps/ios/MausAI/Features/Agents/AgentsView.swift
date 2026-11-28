import SwiftUI

/// Agents directory — GET /api/agents with client-side search.
struct AgentsView: View {
    @EnvironmentObject private var app: AppStateStore
    @EnvironmentObject private var callCenter: CallCenter

    @State private var searchText = ""
    @State private var detailAgent: Agent?
    @State private var loading = false
    @State private var errorText: String?
    @State private var showConversations = false

    private var filtered: [Agent] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return app.agents }
        return app.agents.filter {
            ($0.name ?? "").lowercased().contains(query)
                || ($0.title ?? "").lowercased().contains(query)
                || ($0.model?.model ?? "").lowercased().contains(query)
        }
    }

    var body: some View {
        Group {
            if loading && app.agents.isEmpty {
                VStack {
                    Spacer()
                    ProgressView().tint(Theme.accent)
                    Spacer()
                }
            } else if let errorText, app.agents.isEmpty {
                ErrorState(title: "Could not load agents", message: errorText) {
                    Task { await reload() }
                }
            } else if app.agents.isEmpty {
                EmptyState(icon: "person.2", title: "No agents", message: "Your OpenMausBot server has no agents configured yet.")
            } else {
                list
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Agents")
        .searchable(text: $searchText, prompt: "Search agents")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showConversations = true
                } label: {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                }
            }
        }
        .sheet(item: $detailAgent) { agent in
            NavigationStack {
                AgentDetailView(agentId: agent.id, storeAgent: agent)
            }
            .preferredColorScheme(AppSettings.shared.appearance.colorScheme)
        }
        .sheet(isPresented: $showConversations) {
            NavigationStack {
                ConversationsListView()
            }
            .preferredColorScheme(AppSettings.shared.appearance.colorScheme)
        }
        .refreshable { await reload() }
        .task { await reloadIfNeeded() }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if filtered.isEmpty {
                    EmptyState(icon: "magnifyingglass", title: "No matches", message: "No agent matches “\(searchText)”.")
                } else {
                    ForEach(filtered) { agent in
                        AgentRow(agent: agent) {
                            detailAgent = agent
                        } onCall: {
                            Task { await startCall(agent) }
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func reloadIfNeeded() async {
        guard app.agents.isEmpty else { return }
        await reload()
    }

    private func reload() async {
        loading = true
        errorText = nil
        await app.loadAgents()
        if app.agents.isEmpty {
            errorText = "No agents returned by the server."
        }
        loading = false
    }

    private func startCall(_ agent: Agent) {
        Haptics.tap()
        Task {
            do {
                try await callCenter.startOutgoing(agent: agent, mode: app.voiceConfig?.mode)
            } catch {
                app.pushBanner(BannerData(title: "Call failed", message: error.localizedDescription, tone: .danger, threadId: nil))
            }
        }
    }
}

// MARK: - Agent row

struct AgentRow: View {
    let agent: Agent
    let onTap: () -> Void
    var onCall: (() -> Void)?

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Avatar(url: agent.avatarUrl, colorHex: agent.color, name: agent.displayName, size: 46)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(agent.displayName)
                            .font(Theme.body(15, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        if let unread = agent.unread, unread > 0 {
                            Text("\(unread)")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Theme.accent, in: Capsule())
                        }
                    }
                    HStack(spacing: 6) {
                        ActivityBadge(activity: agent.activity)
                        if let model = agent.model?.display, !model.isEmpty {
                            Text("· \(model)")
                                .font(Theme.caption())
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                    if !agent.subtitle.isEmpty {
                        Text(agent.subtitle)
                            .font(Theme.body(12))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                    if let last = agent.lastInteractionAt {
                        Text("Last interaction \(Fmt.relative(last))")
                            .font(Theme.caption())
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                Spacer(minLength: 0)
                if let onCall {
                    Button(action: onCall) {
                        Image(systemName: "phone.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 34, height: 34)
                            .background(Theme.accentSoft, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(14)
            .cardStyle()
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Agent picker (used by Home quick actions + call settings)

struct AgentPickerSheet: View {
    let title: String
    let icon: String
    let onPick: (Agent) -> Void

    @EnvironmentObject private var app: AppStateStore
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var filtered: [Agent] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return app.agents }
        return app.agents.filter { ($0.name ?? "").lowercased().contains(query) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 10) {
                    if app.agents.isEmpty {
                        EmptyState(icon: "person.2", title: "No agents", message: "Load agents first from the Agents tab.")
                    } else {
                        ForEach(filtered) { agent in
                            AgentRow(agent: agent) {
                                onPick(agent)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Search agents")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(Theme.accent)
                }
            }
            .task {
                if app.agents.isEmpty {
                    await app.loadAgents()
                }
            }
        }
        .preferredColorScheme(AppSettings.shared.appearance.colorScheme)
    }
}
