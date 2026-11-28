import SwiftUI

// MARK: - Agent stat card

struct AgentStatCard: View {
    let icon: String
    let value: String
    let label: String
    var detail: String = ""
    var tint: Color = Theme.accent

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                Text(label)
                    .font(Theme.caption())
                    .foregroundStyle(Theme.textSecondary)
            }
            Text(value)
                .font(Theme.heading(26))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if !detail.isEmpty {
                Text(detail)
                    .font(Theme.caption())
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .cardStyle()
    }
}

// MARK: - Quick actions

struct QuickActions: View {
    let onNewChat: () -> Void
    let onStartCall: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            QuickActionButton(
                title: "New chat",
                icon: "bubble.left.fill",
                tint: Theme.accent,
                action: onNewChat
            )
            QuickActionButton(
                title: "Start call",
                icon: "phone.fill",
                tint: Theme.amber,
                action: onStartCall
            )
        }
    }
}

struct QuickActionButton: View {
    let title: String
    let icon: String
    let tint: Color
    let action: () -> Void

    @State private var pressed = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(Theme.body(14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .cardStyle()
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .light), trigger: pressed)
        .simultaneousGesture(TapGesture().onChanged { _ in pressed.toggle() })
    }
}
