import SwiftUI

/// Settings tab: server/session info, connection (server change re-enters the
/// Welcome flow), device management, notification kinds + push status, voice
/// config summary, appearance, security overview, about and sign-out.
struct SettingsView: View {
    @EnvironmentObject private var app: AppStateStore
    @EnvironmentObject private var settings: AppSettings

    @State private var devices: [DeviceInfo] = []
    @State private var pushStatus: PushStatus?
    @State private var security: SecurityOverview?
    @State private var securityUnavailable = false
    @State private var loadingDevices = false
    @State private var confirmingSignOut = false
    @State private var confirmingServerChange = false
    @State private var devicePendingRevoke: DeviceInfo?

    private var serverURLString: String {
        KeychainStore.string(for: .serverURL) ?? "—"
    }

    private var currentDeviceId: String? {
        KeychainStore.string(for: .deviceID)
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                serverSection
                connectionSection
                devicesSection
                notificationsSection
                voiceSection
                appearanceSection
                securitySection
                aboutSection
                signOutSection
            }
            .padding(16)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Settings")
        .task { await loadAll() }
        .refreshable { await loadAll() }
        .confirmationDialog(
            "Sign out?",
            isPresented: $confirmingSignOut,
            titleVisibility: .visible
        ) {
            Button("Sign out", role: .destructive) {
                Task { await app.signOut() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You will need to pair or sign in again to reach this server.")
        }
        .confirmationDialog(
            "Change server?",
            isPresented: $confirmingServerChange,
            titleVisibility: .visible
        ) {
            Button("Change server", role: .destructive) {
                Task { await app.signOut() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Signing out clears the stored credentials and returns to the server setup screen.")
        }
        .confirmationDialog(
            "Revoke \(devicePendingRevoke?.name ?? "device")?",
            isPresented: deviceRevokeBinding,
            titleVisibility: .visible
        ) {
            Button("Revoke", role: .destructive) {
                if let device = devicePendingRevoke {
                    Task { await revoke(device) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The device will stop receiving pushes and pairing will be invalidated.")
        }
    }

    private var deviceRevokeBinding: Binding<Bool> {
        Binding(
            get: { devicePendingRevoke != nil },
            set: { newValue in
                if !newValue { devicePendingRevoke = nil }
            }
        )
    }

    // MARK: - Server

    private var serverSection: some View {
        card(title: "Server") {
            row(label: "Name", value: app.session?.server?.name ?? "—")
            row(label: "Version", value: app.session?.server?.version ?? "—")
            HStack {
                Text("OpenMausBot")
                    .font(Theme.body(13))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                let connected = app.session?.server?.omb?.connected ?? app.serverStatus?.omb?.connected
                HStack(spacing: 6) {
                    StatusDot(status: connected == true ? .online : .offline, size: 8)
                    Text(connected == true ? "Connected" : "Disconnected")
                        .font(Theme.body(13, weight: .medium))
                        .foregroundStyle(connected == true ? Theme.accent : Theme.danger)
                }
            }
        }
    }

    // MARK: - Connection

    private var connectionSection: some View {
        card(title: "Connection") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Server URL")
                    .font(Theme.body(13))
                    .foregroundStyle(Theme.textSecondary)
                Text(serverURLString)
                    .font(Theme.mono(12))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    StatusDot(status: connectionStatus, size: 8)
                    Text(connectionCaption)
                        .font(Theme.caption())
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            Button {
                confirmingServerChange = true
            } label: {
                Label("Change server", systemImage: "arrow.triangle.2.circlepath")
                    .font(Theme.body(14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(Theme.textPrimary)
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
    }

    private var connectionStatus: StatusDot.Status {
        switch app.connection {
        case .connected: return .online
        case .connecting, .reconnecting: return .warning
        case .idle, .closed: return .offline
        }
    }

    private var connectionCaption: String {
        switch app.connection {
        case .connected: return "WebSocket live"
        case .connecting: return "Connecting…"
        case .reconnecting: return "Reconnecting…"
        case .idle: return "Not connected"
        case .closed: return "Offline"
        }
    }

    // MARK: - Devices

    private var devicesSection: some View {
        card(title: "Devices", trailing: "\(devices.count)") {
            if devices.isEmpty && loadingDevices {
                HStack {
                    Spacer()
                    ProgressView().tint(Theme.accent)
                    Spacer()
                }
                .padding(.vertical, 8)
            } else if devices.isEmpty {
                Text("No devices registered on this server.")
                    .font(Theme.body(12.5))
                    .foregroundStyle(Theme.textTertiary)
            } else {
                VStack(spacing: 10) {
                    ForEach(devices) { device in
                        deviceRow(device)
                    }
                }
            }
        }
    }

    private func deviceRow(_ device: DeviceInfo) -> some View {
        let isCurrent = device.id == currentDeviceId
        return HStack(spacing: 12) {
            Image(systemName: deviceIcon(device))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(device.name ?? "Device")
                        .font(Theme.body(14, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if isCurrent {
                        ChipLabel(text: "This device", tint: Theme.accent)
                    }
                }
                HStack(spacing: 6) {
                    if let platform = device.platform {
                        Text(platform)
                            .font(Theme.caption())
                            .foregroundStyle(Theme.textTertiary)
                    }
                    if let lastSeen = device.lastSeenAt {
                        Text("· seen \(Fmt.relative(lastSeen))")
                            .font(Theme.caption())
                            .foregroundStyle(Theme.textTertiary)
                    }
                    if device.push?.registered == true {
                        StatusDot(status: .online, size: 7)
                    }
                }
            }
            Spacer(minLength: 0)
            if !isCurrent {
                Button(role: .destructive) {
                    devicePendingRevoke = device
                } label: {
                    Text("Revoke")
                        .font(Theme.caption())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Theme.dangerSoft, in: Capsule())
                        .foregroundStyle(Theme.danger)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func deviceIcon(_ device: DeviceInfo) -> String {
        let platform = (device.platform ?? "").lowercased()
        if platform.contains("ios") || platform.contains("iphone") || platform.contains("ipad") {
            return "iphone"
        }
        if platform.contains("mac") {
            return "laptopcomputer"
        }
        return "desktopcomputer"
    }

    // MARK: - Notifications

    private var notificationsSection: some View {
        card(title: "Notifications") {
            VStack(spacing: 12) {
                ForEach(PushKind.allCases) { kind in
                    Toggle(isOn: kindBinding(kind)) {
                        Label(kind.title, systemImage: kind.icon)
                            .font(Theme.body(14, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                    }
                    .tint(Theme.accent)
                }
            }
            .padding(.bottom, 2)

            Divider()
                .overlay(Theme.border)

            VStack(spacing: 8) {
                pushStatusRow("Alert pushes", registered: pushStatus?.alert?.registered)
                pushStatusRow("VoIP pushes", registered: pushStatus?.voip?.registered)
                pushStatusRow("APNs configured", registered: pushStatus?.apns?.configured)
            }
        }
    }

    private func pushStatusRow(_ label: String, registered: Bool?) -> some View {
        HStack {
            Text(label)
                .font(Theme.body(13))
                .foregroundStyle(Theme.textSecondary)
            Spacer()
            HStack(spacing: 6) {
                StatusDot(status: registered == true ? .online : .offline, size: 7)
                Text(pushStatusText(registered))
                    .font(Theme.body(12.5, weight: .medium))
                    .foregroundStyle(registered == true ? Theme.accent : Theme.textTertiary)
            }
        }
    }

    private func pushStatusText(_ registered: Bool?) -> String {
        guard let registered else { return "—" }
        return registered ? "Registered" : "Not registered"
    }

    private func kindBinding(_ kind: PushKind) -> Binding<Bool> {
        Binding(
            get: { settings.notificationKinds.contains(kind) },
            set: { on in
                if on {
                    settings.notificationKinds.insert(kind)
                } else {
                    settings.notificationKinds.remove(kind)
                }
                Task { await app.syncPushRegistration() }
            }
        )
    }

    // MARK: - Voice

    private var voiceSection: some View {
        card(title: "Voice") {
            row(label: "Call mode", value: app.voiceConfig?.mode?.rawValue.capitalized ?? "—")
            row(label: "STT provider", value: app.voiceConfig?.stt?.provider ?? "—")
            row(label: "TTS provider", value: app.voiceConfig?.tts?.provider ?? "—")
        }
    }

    // MARK: - Appearance

    private var appearanceSection: some View {
        card(title: "Appearance") {
            Picker("Appearance", selection: $settings.appearance) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    // MARK: - Security

    private var securitySection: some View {
        card(title: "Security") {
            if let security {
                row(label: "Active sessions", value: security.activeSessions.map { "\($0)" } ?? "\(devices.count) devices")
                row(label: "Failed logins", value: security.failedLogins.map { "\($0)" } ?? "—")
                if let last = security.lastFailedLoginAt {
                    row(label: "Last failed login", value: Fmt.relative(last))
                }
            } else if securityUnavailable {
                row(label: "Active sessions", value: "\(devices.count) devices")
                Text("GET /api/security/overview is not available on this server.")
                    .font(Theme.caption())
                    .foregroundStyle(Theme.textTertiary)
            } else {
                HStack {
                    Spacer()
                    ProgressView().tint(Theme.accent)
                    Spacer()
                }
                .padding(.vertical, 6)
            }
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        card(title: "About") {
            row(label: "App version", value: appVersion)
            row(label: "Server version", value: app.session?.server?.version ?? app.serverStatus?.backend?.version ?? "—")
            if let url = URL(string: serverURLString), url.scheme != nil {
                Link(destination: url) {
                    HStack {
                        Label("Server dashboard", systemImage: "safari")
                            .font(Theme.body(14, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            }
        }
    }

    // MARK: - Sign out

    private var signOutSection: some View {
        Button(role: .destructive) {
            confirmingSignOut = true
        } label: {
            Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                .font(Theme.body(15, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Theme.dangerSoft, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
                .foregroundStyle(Theme.danger)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Shared building blocks

    private func card<Content: View>(
        title: String,
        trailing: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: title, trailing: trailing)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    private func row(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(Theme.body(13))
                .foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(value)
                .font(Theme.body(13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
        }
    }

    // MARK: - Data

    private func loadAll() async {
        await app.refreshSession()
        await loadDevices()
        await loadPushStatus()
        await loadSecurity()
        if app.voiceConfig == nil {
            await app.loadVoiceConfig()
        }
    }

    private func loadDevices() async {
        loadingDevices = true
        defer { loadingDevices = false }
        devices = (try? await app.api?.devices()) ?? []
    }

    private func loadPushStatus() async {
        pushStatus = try? await app.api?.pushStatus()
    }

    private func loadSecurity() async {
        do {
            security = try await app.api?.securityOverview()
            securityUnavailable = false
        } catch {
            security = nil
            securityUnavailable = true
        }
    }

    private func revoke(_ device: DeviceInfo) async {
        do {
            try await app.api?.deleteDevice(id: device.id)
            Haptics.success()
            await loadDevices()
        } catch {
            Haptics.error()
            app.pushBanner(BannerData(
                title: "Revoke failed",
                message: error.localizedDescription,
                tone: .danger,
                threadId: nil
            ))
        }
    }
}
