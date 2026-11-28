import SwiftUI

/// All conversations — GET /api/conversations with server-side search
/// (GET /api/search?q=, debounced) and NavigationStack push into
/// ConversationView. Presented from Home ("See all") and the Agents toolbar.
struct ConversationsListView: View {
    @EnvironmentObject private var app: AppStateStore

    @State private var searchText = ""
    @State private var searchResults: [SearchHit]?
    @State private var searching = false
    @State private var errorText: String?
    @State private var searchDebounce: Task<Void, Never>?

    var body: some View {
        Group {
            if let hits = searchResults {
                searchList(hits)
            } else if app.conversations.isEmpty && errorText != nil {
                ErrorState(title: "Could not load conversations", message: errorText ?? "") {
                    Task { await reload() }
                }
            } else if app.conversations.isEmpty {
                VStack {
                    Spacer()
                    if searching {
                        ProgressView().tint(Theme.accent)
                    } else {
                        EmptyState(
                            icon: "bubble.left.and.bubble.right",
                            title: "No conversations",
                            message: "Chats with your agents will appear here. Start one from an agent card."
                        )
                    }
                    Spacer()
                }
            } else {
                conversationList
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Conversations")
        .searchable(text: $searchText, prompt: "Search messages")
        .onChange(of: searchText) { _, newValue in
            scheduleSearch(newValue)
        }
        .refreshable { await reload() }
        .task { await reloadIfNeeded() }
        .onDisappear { searchDebounce?.cancel() }
    }

    // MARK: - Lists

    private var conversationList: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(app.conversations) { conversation in
                    NavigationLink {
                        ConversationView(summary: conversation)
                    } label: {
                        ConversationRow(conversation: conversation)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
    }

    private func searchList(_ hits: [SearchHit]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if searching {
                    HStack {
                        Spacer()
                        ProgressView().tint(Theme.accent)
                        Spacer()
                    }
                    .padding(.vertical, 12)
                }
                if hits.isEmpty && !searching {
                    EmptyState(
                        icon: "magnifyingglass",
                        title: "No matches",
                        message: "Nothing found for “\(searchText)”."
                    )
                } else {
                    ForEach(hits) { hit in
                        searchRow(hit)
                    }
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder private func searchRow(_ hit: SearchHit) -> some View {
        if let threadId = hit.threadId, !threadId.isEmpty {
            NavigationLink {
                ConversationView(
                    threadId: threadId,
                    agentId: hit.agentId,
                    agentName: hit.agentName ?? hit.title ?? "Conversation"
                )
            } label: {
                SearchHitRow(hit: hit)
            }
            .buttonStyle(.plain)
        } else {
            SearchHitRow(hit: hit)
        }
    }

    // MARK: - Data

    private func reloadIfNeeded() async {
        guard app.conversations.isEmpty else { return }
        await reload()
    }

    private func reload() async {
        errorText = nil
        await app.loadConversations()
        if app.conversations.isEmpty {
            errorText = "No conversations returned by the server."
        }
    }

    /// Debounced server search — GET /api/search?q=.
    private func scheduleSearch(_ raw: String) {
        searchDebounce?.cancel()
        let query = raw.trimmingCharacters(in: .whitespaces)
        guard query.count >= 2 else {
            searchResults = nil
            searching = false
            return
        }
        searching = true
        searchDebounce = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await runSearch(query)
        }
    }

    private func runSearch(_ query: String) async {
        defer { searching = false }
        do {
            let response = try await app.api?.search(query: query)
            guard !Task.isCancelled else { return }
            searchResults = response?.hits ?? []
            errorText = nil
        } catch {
            guard !Task.isCancelled else { return }
            searchResults = []
            errorText = error.localizedDescription
        }
    }
}

// MARK: - Search hit row

struct SearchHitRow: View {
    let hit: SearchHit

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(Theme.accentSoft)
                    .frame(width: 34, height: 34)
                Image(systemName: "text.magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.accent)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(hit.title ?? hit.agentName ?? "Message")
                    .font(Theme.body(14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Text(hit.displayText)
                    .font(Theme.body(12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if let agentName = hit.agentName {
                        Text(agentName)
                            .font(Theme.caption())
                            .foregroundStyle(Theme.textTertiary)
                    }
                    Text(Fmt.relative(hit.at))
                        .font(Theme.caption())
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(14)
        .cardStyle()
    }
}
