import SwiftUI

/// Live timeline fed by AppStateStore.activity (populated from WS `omb`
/// frames: bot messages, notifies, calls, screen/config/routine events) and
/// seeded from GET /api/notifications on first open. Pending approval /
/// question entries expose inline Allow/Deny quick actions.
struct ActivityView: View {
    @EnvironmentObject private var app: AppStateStore

    enum Filter: String, CaseIterable, Identifiable {
        case all
        case messages
        case approvals
        case calls
        case system

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return "All"
            case .messages: return "Messages"
            case .approvals: return "Approvals"
            case .calls: return "Calls"
            case .system: return "System"
            }
        }

        func matches(_ kind: ActivityEntryItem.Kind) -> Bool {
            switch self {
            case .all: return true
            case .messages: return kind == .message || kind == .notify
            case .approvals: return kind == .approval || kind == .question
            case .calls: return kind == .call
            case .system: return kind == .screen || kind == .config || kind == .routine
            }
        }
    }

    @State private var filter: Filter = .all

    private var entries: [ActivityEntryItem] {
        app.activity.filter { filter.matches($0.kind) }
    }

    var body: some View {
        VStack(spacing: 0) {
            filterBar
                .padding(.top, 8)

            if entries.isEmpty {
                ScrollView {
                    EmptyState(
                        icon: "dot.radiowaves.left.and.right",
                        title: "No activity",
                        message: "Agent messages, approvals, calls and routine events will stream in here live."
                    )
                    .padding(.top, 60)
                }
            } else {
                list
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Activity")
        .task { await seed() }
        .refreshable { await seed(force: true) }
    }

    // MARK: - Sections

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Filter.allCases) { item in
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) {
                            filter = item
                        }
                    } label: {
                        Text(item.title)
                            .font(Theme.body(13, weight: .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(
                                filter == item ? Theme.accent : Theme.surface,
                                in: Capsule()
                            )
                            .foregroundStyle(filter == item ? Color.black.opacity(0.85) : Theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(entries) { entry in
                    ActivityRow(
                        entry: entry,
                        agent: resolveAgent(for: entry),
                        onTap: { open(entry) },
                        onAnswer: { option in
                            Task { await app.answerActivityCard(entry: entry, option: option) }
                        }
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
        }
    }

    // MARK: - Data

    private func seed(force: Bool = false) async {
        if app.notifications.isEmpty || force {
            await app.loadNotifications()
        }
        app.seedActivityFromNotifications()
        if app.conversations.isEmpty {
            await app.loadConversations()
        }
    }

    private func resolveAgent(for entry: ActivityEntryItem) -> Agent? {
        guard let threadId = entry.threadId,
              let summary = app.conversations.first(where: { $0.threadId == threadId }),
              let agentId = summary.agentId else { return nil }
        return app.agents.first { $0.id == agentId }
    }

    private func open(_ entry: ActivityEntryItem) {
        guard let threadId = entry.threadId, !threadId.isEmpty else { return }
        let agent = resolveAgent(for: entry)
        app.openThread(threadId: threadId, agentName: agent?.displayName ?? entry.title)
    }
}

// MARK: - Activity row

struct ActivityRow: View {
    let entry: ActivityEntryItem
    var agent: Agent? = nil
    let onTap: () -> Void
    var onAnswer: (String) -> Void = { _ in }

    private var pendingOptions: [String] {
        entry.answered ? [] : (entry.options ?? []).filter { !$0.isEmpty }
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    kindIcon
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.title)
                            .font(Theme.body(14, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if let detail = entry.detail, !detail.isEmpty {
                            Text(detail)
                                .font(Theme.body(12.5))
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(2)
                        }
                        HStack(spacing: 6) {
                            Text(Fmt.relative(entry.at))
                                .font(Theme.caption())
                                .foregroundStyle(Theme.textTertiary)
                            if let agent {
                                Text("· \(agent.displayName)")
                                    .font(Theme.caption())
                                    .foregroundStyle(Theme.textTertiary)
                                    .lineLimit(1)
                            }
                            if entry.answered {
                                Label(entry.outcome ?? "Answered", systemImage: "checkmark.circle")
                                    .font(Theme.caption())
                                    .foregroundStyle(Theme.accent)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    if let agent {
                        Avatar(url: agent.avatarUrl, colorHex: agent.color, name: agent.displayName, size: 30)
                    }
                }

                if !pendingOptions.isEmpty {
                    ApprovalQuickCard(
                        options: pendingOptions,
                        allowKey: nil,
                        onOption: onAnswer
                    )
                }
            }
            .padding(14)
            .cardStyle()
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var kindIcon: some View {
        let content = Self.icon(for: entry.kind)
        ZStack {
            Circle()
                .fill(content.tint.opacity(0.15))
                .frame(width: 34, height: 34)
            Image(systemName: content.name)
                .font(.system(size: 14))
                .foregroundStyle(content.tint)
        }
    }

    static func icon(for kind: ActivityEntryItem.Kind) -> (name: String, tint: Color) {
        switch kind {
        case .message: return ("bubble.left.fill", Theme.accent)
        case .notify: return ("bell.fill", Theme.gray)
        case .approval: return ("checkmark.shield", Theme.amber)
        case .question: return ("questionmark.circle", Theme.amber)
        case .screen: return ("desktopcomputer", Theme.accent)
        case .call: return ("phone.fill", Theme.accent)
        case .config: return ("gearshape.fill", Theme.gray)
        case .routine: return ("timer", Theme.amber)
        }
    }
}

// MARK: - Quick approval card

/// Compact Allow/Deny grid used inline on pending activity entries and in
/// AgentDetailView's activity section.
struct ApprovalQuickCard: View {
    let options: [String]
    var allowKey: String? = nil
    var busy: Bool = false
    let onOption: (String) -> Void

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
            spacing: 8
        ) {
            ForEach(options, id: \.self) { option in
                Button {
                    onOption(option)
                } label: {
                    Text(option)
                        .font(Theme.body(12.5, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(isAllow(option) ? Theme.accent : Theme.surfaceAlt, in: Capsule())
                        .foregroundStyle(isAllow(option) ? Color.black.opacity(0.85) : Theme.textPrimary)
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }
        }
    }

    private var allow: String? {
        if let allowKey, options.contains(allowKey) { return allowKey }
        return options.first { $0.lowercased() == "allow" || $0.lowercased() == "approve" }
    }

    private func isAllow(_ option: String) -> Bool {
        option == allow
    }
}
