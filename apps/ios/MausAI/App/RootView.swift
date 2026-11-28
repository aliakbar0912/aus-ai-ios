import SwiftUI

/// Root switch: Welcome flow ↔ main tab shell, plus global overlays
/// (notification banner, chat cover, incoming/live call cover).
struct RootView: View {
    @EnvironmentObject private var app: AppStateStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var callCenter: CallCenter

    var body: some View {
        ZStack(alignment: .top) {
            switch app.phase {
            case .booting:
                bootingView
            case .welcome:
                WelcomeView()
            case .main:
                mainTabs
            }

            if let banner = app.activeBanner {
                BannerView(banner: banner) {
                    if let threadId = banner.threadId {
                        app.openThread(threadId: threadId, agentName: banner.title)
                    }
                    app.dismissBanner()
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(10)
            }
        }
        .animation(.spring(duration: 0.35), value: app.activeBanner)
        .background(Theme.background.ignoresSafeArea())
        .fullScreenCover(item: $app.chatRequest) { request in
            NavigationStack {
                ConversationView(
                    threadId: request.threadId,
                    agentId: request.agentId,
                    agentName: request.agentName,
                    avatarUrl: request.avatarUrl,
                    colorHex: request.colorHex
                )
            }
            .environmentObject(app)
            .environmentObject(settings)
        }
        .fullScreenCover(item: callOverlayItem) { overlay in
            switch overlay {
            case .incoming(let call):
                IncomingCallView(
                    call: call,
                    onAccept: { Task { await callCenter.acceptIncoming(call: call) } },
                    onDecline: { Task { await callCenter.declineIncoming(call: call) } }
                )
                    .environmentObject(app)
                    .environmentObject(callCenter)
            case .live(let session):
                CallScreen(session: session)
                    .environmentObject(app)
                    .environmentObject(callCenter)
            }
        }
        .task {
            await app.boot()
        }
    }

    private enum CallOverlayBox: Identifiable {
        case incoming(Call)
        case live(CallSession)

        var id: String {
            switch self {
            case .incoming(let call): return "incoming-\(call.id)"
            case .live(let session): return "live-\(session.id)"
            }
        }
    }

    private var callOverlayItem: Binding<CallOverlayBox?> {
        Binding<CallOverlayBox?>(
            get: {
                switch callCenter.overlay {
                case .incoming(let call): return .incoming(call)
                case .live(let session): return .live(session)
                case nil: return nil
                }
            },
            set: { newValue in
                switch newValue {
                case .incoming(let call): callCenter.overlay = .incoming(call)
                case .live(let session): callCenter.overlay = .live(session)
                case nil: callCenter.overlay = nil
                }
            }
        )
    }

    private var bootingView: some View {
        VStack(spacing: 16) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(Theme.accentGradient)
            Text("MAUS AI")
                .font(Theme.heading(24))
                .foregroundStyle(Theme.textPrimary)
            ProgressView()
                .tint(Theme.accent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
    }

    private var mainTabs: some View {
        TabView {
            NavigationStack {
                HomeView()
            }
            .tabItem { Label("Home", systemImage: "house.fill") }
            .badge(app.unreadNotificationCount)

            NavigationStack {
                AgentsView()
            }
            .tabItem { Label("Agents", systemImage: "person.2.fill") }

            NavigationStack {
                CallsView()
            }
            .tabItem { Label("Calls", systemImage: "phone.fill") }

            NavigationStack {
                ActivityView()
            }
            .tabItem { Label("Activity", systemImage: "dot.radiowaves.left.and.right") }

            NavigationStack {
                SettingsView()
            }
            .tabItem { Label("Settings", systemImage: "gearshape.fill") }
        }
        .tint(Theme.accent)
    }
}

/// In-app notification banner for WS `omb notify` frames while the app is active.
struct BannerView: View {
    let banner: BannerData
    let onTap: () -> Void

    private var tint: Color {
        switch banner.tone {
        case .info: return Theme.accent
        case .success: return Theme.accent
        case .warning: return Theme.amber
        case .danger: return Theme.danger
        }
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Circle()
                    .fill(tint)
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(banner.title)
                        .font(Theme.body(14, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if let message = banner.message, !message.isEmpty {
                        Text(message)
                            .font(Theme.body(12))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(14)
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 18, y: 6)
        }
        .buttonStyle(.plain)
    }
}
