import SwiftUI

/// Notification center sheet — GET /api/notifications, mark read
/// (POST /api/notifications/read), tap-through to the related thread.
struct NotificationSheet: View {
    @EnvironmentObject private var app: AppStateStore
    @Environment(\.dismiss) private var dismiss

    @State private var loading = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Group {
                if loading && app.notifications.isEmpty {
                    VStack {
                        Spacer()
                        ProgressView().tint(Theme.accent)
                        Spacer()
                    }
                } else if let errorText, app.notifications.isEmpty {
                    ErrorState(title: "Could not load notifications", message: errorText) {
                        Task { await reload() }
                    }
                } else if app.notifications.isEmpty {
                    EmptyState(icon: "bell.slash", title: "No notifications", message: "Approvals, questions and results will land here.")
                } else {
                    list
                }
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                        .foregroundStyle(Theme.accent)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Mark all read") {
                        Task { await app.markAllNotificationsRead() }
                    }
                    .font(Theme.body(13, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .disabled(app.unreadNotificationCount == 0)
                }
            }
            .refreshable { await reload() }
            .task {
                if app.notifications.isEmpty {
                    await reload()
                }
            }
        }
        .preferredColorScheme(AppSettings.shared.appearance.colorScheme)
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(app.notifications) { item in
                    NotificationRow(item: item) {
                        open(item)
                    }
                }
            }
            .padding(16)
        }
    }

    private func open(_ item: NotificationItem) {
        if let threadId = item.threadId, !threadId.isEmpty {
            dismiss()
            app.openThread(threadId: threadId, agentName: item.title ?? "MAUS")
        }
        if (item.read ?? false) == false {
            Task {
                try? await app.api?.markNotificationsRead(ids: [item.id])
                await app.loadNotifications()
            }
        }
    }

    private func reload() async {
        loading = true
        errorText = nil
        do {
            let items = try await app.api?.notifications(limit: 50)
            if let items {
                // Replace via the store merge so WS-sourced items survive.
                let existingIds = Set(items.map(\.id))
                app.notifications = items + app.notifications.filter { !existingIds.contains($0.id) }
            }
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }
}

struct NotificationRow: View {
    let item: NotificationItem
    let onTap: () -> Void

    private var icon: String {
        switch item.kind {
        case "approval": return "checkmark.shield"
        case "question": return "questionmark.circle"
        case "done": return "checkmark.circle"
        case "call": return "phone.fill"
        default: return "bell"
        }
    }

    private var tint: Color {
        switch item.kind {
        case "approval": return Theme.amber
        case "question": return Theme.amber
        case "done": return Theme.accent
        case "call": return Theme.accent
        default: return Theme.gray
        }
    }

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.15))
                        .frame(width: 34, height: 34)
                    Image(systemName: icon)
                        .font(.system(size: 14))
                        .foregroundStyle(tint)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.title ?? "Notification")
                            .font(Theme.body(14, weight: (item.read ?? false) ? .regular : .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        if (item.read ?? false) == false {
                            StatusDot(status: .online, size: 7)
                        }
                    }
                    if let body = item.body, !body.isEmpty {
                        Text(body)
                            .font(Theme.body(12.5))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                    }
                    Text(Fmt.relative(item.createdAt))
                        .font(Theme.caption())
                        .foregroundStyle(Theme.textTertiary)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .cardStyle()
        }
        .buttonStyle(.plain)
    }
}
