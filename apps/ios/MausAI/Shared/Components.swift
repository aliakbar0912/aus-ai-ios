import SwiftUI

// MARK: - Avatar

/// Avatar with auth-scoped remote image support, initials fallback and an
/// optional activity ring.
struct Avatar: View {
    var url: String?
    var colorHex: String?
    var name: String?
    var size: CGFloat = 44
    var showRing: Bool = false

    var body: some View {
        Group {
            if let raw = url, let remote = URL(string: raw) {
                AuthRemoteImage(url: remote, name: name, colorHex: colorHex)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                initialsCircle
            }
        }
        .frame(width: size, height: size)
        .overlay {
            if showRing {
                Circle()
                    .strokeBorder(Theme.accent, lineWidth: 2)
                    .frame(width: size + 6, height: size + 6)
            }
        }
    }

    private var initialsCircle: some View {
        Circle()
            .fill(backgroundColor)
            .overlay(
                Text(Fmt.initials(name))
                    .font(.system(size: size * 0.38, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.95))
            )
    }

    private var backgroundColor: Color {
        Fmt.hexColor(colorHex) ?? Fmt.color(forName: name)
    }
}

// MARK: - StatusDot

struct StatusDot: View {
    enum Status {
        case online     // mint
        case warning    // amber
        case offline    // red
        case neutral    // gray

        var color: Color {
            switch self {
            case .online: return Theme.accent
            case .warning: return Theme.amber
            case .offline: return Theme.danger
            case .neutral: return Theme.gray
            }
        }
    }

    let status: Status
    var size: CGFloat = 9

    var body: some View {
        Circle()
            .fill(status.color)
            .frame(width: size, height: size)
            .shadow(color: status.color.opacity(0.7), radius: size * 0.45)
    }
}

// MARK: - Gauge

/// Compact circular gauge (0…1) with a value label.
struct Gauge: View {
    let value: Double // 0…1
    let label: String
    var tint: Color = Theme.accent
    var size: CGFloat = 54

    var body: some View {
        let clamped = min(1, max(0, value))
        ZStack {
            Circle()
                .stroke(Theme.surfaceAlt, lineWidth: 6)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(
                    AngularGradient(
                        colors: [tint.opacity(0.55), tint],
                        center: .center,
                        startAngle: .degrees(-90),
                        endAngle: .degrees(270)
                    ),
                    style: StrokeStyle(lineWidth: 6, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.5), value: clamped)
            VStack(spacing: 0) {
                Text(Fmt.percent(clamped * 100))
                    .font(.system(size: size * 0.22, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.textPrimary)
                Text(label)
                    .font(.system(size: size * 0.16, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - PulsingRing

/// Expanding fading rings — used behind the avatar on incoming call / ringing.
struct PulsingRing: View {
    var color: Color = Theme.accent
    var size: CGFloat = 150
    @State private var animate = false

    var body: some View {
        ZStack {
            ring(delay: 0)
            ring(delay: 0.6)
        }
        .frame(width: size, height: size)
    }

    private func ring(delay: Double) -> some View {
        Circle()
            .stroke(color.opacity(0.5), lineWidth: 2)
            .frame(width: size, height: size)
            .scaleEffect(animate ? 1.6 : 0.9)
            .opacity(animate ? 0 : 0.8)
            .animation(
                .easeOut(duration: 1.8).repeatForever(autoreverses: false).delay(delay),
                value: animate
            )
            .onAppear { animate = true }
    }
}

// MARK: - EmptyState / ErrorState

struct EmptyState: View {
    let icon: String
    let title: String
    var message: String? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.textTertiary)
            Text(title)
                .font(Theme.headline())
                .foregroundStyle(Theme.textPrimary)
            if let message {
                Text(message)
                    .font(Theme.body(13))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .padding(.horizontal, 24)
    }
}

struct ErrorState: View {
    let title: String
    let message: String
    var retryTitle: String = "Retry"
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.danger)
            Text(title)
                .font(Theme.headline())
                .foregroundStyle(Theme.textPrimary)
            Text(message)
                .font(Theme.body(13))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
            Button(action: retry) {
                Text(retryTitle)
                    .font(Theme.body(14, weight: .semibold))
                    .padding(.horizontal, 22)
                    .padding(.vertical, 9)
                    .background(Theme.accent.opacity(0.16), in: Capsule())
                    .foregroundStyle(Theme.accent)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .padding(.horizontal, 24)
    }
}

// MARK: - ActivityBadge

/// Agent activity indicator per contract: working (spinner), waiting-on-you
/// (amber), idle (gray), no-signal (red).
struct ActivityBadge: View {
    let activity: AgentActivity

    var body: some View {
        HStack(spacing: 5) {
            switch activity {
            case .working:
                ProgressView()
                    .controlSize(.mini)
                    .tint(Theme.accent)
                Text("Working")
            case .waitingOnYou:
                StatusDot(status: .warning)
                Text("Waiting on you")
            case .idle:
                StatusDot(status: .neutral)
                Text("Idle")
            case .noSignal:
                StatusDot(status: .offline)
                Text("No signal")
            case .dead:
                StatusDot(status: .offline)
                Text("Offline")
            case .parked:
                StatusDot(status: .neutral)
                Text("Parked")
            }
        }
        .font(Theme.caption())
        .foregroundStyle(textColor)
    }

    private var textColor: Color {
        switch activity {
        case .working: return Theme.accent
        case .waitingOnYou: return Theme.amber
        case .noSignal, .dead: return Theme.danger
        default: return Theme.textSecondary
        }
    }
}

// MARK: - Section header

struct SectionHeader: View {
    let title: String
    var trailing: String? = nil

    var body: some View {
        HStack {
            Text(title)
                .font(Theme.heading(15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(Theme.caption())
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }
}

// MARK: - Chip

struct ChipLabel: View {
    let text: String
    var tint: Color = Theme.accent

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.15), in: Capsule())
            .foregroundStyle(tint)
    }
}
