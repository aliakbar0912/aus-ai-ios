import SwiftUI

/// First-run pairing flow:
///   1. Server URL entry (https enforced unless the http toggle is on)
///   2. Reachability probe against GET /api/auth/session
///   3. Credentials: 6-digit pairing code (POST /api/devices/pair/claim),
///      owner password (POST /api/auth/login) or first-run bootstrap
///      (POST /api/auth/bootstrap, only while the server has no owner).
/// The pairing code itself is created by the admin dashboard
/// (POST /api/devices/pair/start) or printed to the server log.
struct WelcomeView: View {
    @EnvironmentObject private var app: AppStateStore
    @EnvironmentObject private var settings: AppSettings

    enum Step {
        case serverURL
        case credentials
    }

    enum Mode: String, CaseIterable, Identifiable {
        case pairingCode
        case password
        case bootstrap

        var id: String { rawValue }

        var title: String {
            switch self {
            case .pairingCode: return "Pairing code"
            case .password: return "Owner password"
            case .bootstrap: return "First-time setup"
            }
        }

        var caption: String {
            switch self {
            case .pairingCode:
                return "Open the admin dashboard (or the server log), start pairing and type the 6-digit code here."
            case .password:
                return "Sign in with the owner password you set when installing the server."
            case .bootstrap:
                return "Your server has no owner yet. Choose a server name and password to claim it."
            }
        }
    }

    @State private var step: Step = .serverURL
    @State private var serverURLText = ""
    @State private var allowHTTP = false
    @State private var probedURL: URL?
    @State private var serverName: String?
    @State private var mode: Mode = .pairingCode
    @State private var pairingCode = ""
    @State private var password = ""
    @State private var bootstrapServerName = ""
    @State private var working = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header

                    if step == .serverURL {
                        serverURLSection
                    } else {
                        credentialsSection
                    }

                    if let errorText {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(Theme.body(13))
                            .foregroundStyle(Theme.danger)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.dangerSoft, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding(20)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Theme.accentGradient)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MAUS AI")
                        .font(Theme.heading(26))
                        .foregroundStyle(Theme.textPrimary)
                    Text("Command center for your self-hosted agents")
                        .font(Theme.body(13))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .padding(.top, 12)
    }

    // MARK: - Step 1

    private var serverURLSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Server address")
                .font(Theme.headline())
                .foregroundStyle(Theme.textPrimary)

            TextField("https://maus.example.com", text: $serverURLText)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(Theme.mono(14))
                .padding(14)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                .foregroundStyle(Theme.textPrimary)
                .submitLabel(.next)
                .onSubmit { Task { await probe() } }

            Toggle(isOn: Binding(
                get: { settings.allowInsecureHTTP || allowHTTP },
                set: {
                    allowHTTP = $0
                    settings.allowInsecureHTTP = $0
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Allow plain http://")
                        .font(Theme.body(14))
                        .foregroundStyle(Theme.textPrimary)
                    Text("Only enable for local-network debugging. Production servers must use https.")
                        .font(Theme.caption())
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .tint(Theme.accent)

            Button {
                Task { await probe() }
            } label: {
                buttonLabel(title: working ? "Connecting…" : "Connect")
            }
            .disabled(working || normalizedURL == nil)
        }
        .cardStyle()
    }

    // MARK: - Step 2

    private var credentialsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                StatusDot(status: .online)
                VStack(alignment: .leading, spacing: 1) {
                    Text(serverName ?? probedURL?.host ?? "Server")
                        .font(Theme.headline())
                        .foregroundStyle(Theme.textPrimary)
                    Text(probedURL?.absoluteString ?? "")
                        .font(Theme.mono(11))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                Spacer()
                Button("Change") {
                    step = .serverURL
                    errorText = nil
                }
                .font(Theme.body(13, weight: .semibold))
                .foregroundStyle(Theme.accent)
            }

            Picker("Method", selection: $mode) {
                ForEach(availableModes) { candidate in
                    Text(candidate.title).tag(candidate)
                }
            }
            .pickerStyle(.segmented)
            .tint(Theme.accent)

            Text(mode.caption)
                .font(Theme.body(13))
                .foregroundStyle(Theme.textSecondary)

            switch mode {
            case .pairingCode:
                TextField("123456", text: $pairingCode)
                    .keyboardType(.numberPad)
                    .font(Theme.mono(22))
                    .multilineTextAlignment(.center)
                    .tracking(6)
                    .padding(14)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(Theme.textPrimary)

            case .password:
                SecureField("Owner password", text: $password)
                    .textContentType(.password)
                    .font(Theme.body(15))
                    .padding(14)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(Theme.textPrimary)
                TextField("Device name", text: $deviceName)
                    .font(Theme.body(15))
                    .padding(14)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(Theme.textPrimary)

            case .bootstrap:
                TextField("Server name", text: $bootstrapServerName)
                    .font(Theme.body(15))
                    .padding(14)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(Theme.textPrimary)
                SecureField("Choose owner password", text: $password)
                    .textContentType(.newPassword)
                    .font(Theme.body(15))
                    .padding(14)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(Theme.textPrimary)
                TextField("Device name", text: $deviceName)
                    .font(Theme.body(15))
                    .padding(14)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(Theme.textPrimary)
            }

            Button {
                Task { await authenticate() }
            } label: {
                buttonLabel(title: working ? "Pairing…" : "Continue")
            }
            .disabled(working || !inputValid)
        }
        .cardStyle()
    }

    @State private var deviceName = UIDevice.current.name

    private var availableModes: [Mode] {
        // Bootstrap is opt-in via the picker; it 409s once an owner exists,
        // which we surface as guidance to switch methods.
        Mode.allCases
    }

    private var inputValid: Bool {
        switch mode {
        case .pairingCode:
            return pairingCode.count == 6 && pairingCode.allSatisfy(\.isNumber)
        case .password:
            return !password.isEmpty && !deviceName.isEmpty
        case .bootstrap:
            return !password.isEmpty && !deviceName.isEmpty
        }
    }

    // MARK: - Actions

    private var normalizedURL: URL? {
        Self.normalizeURL(serverURLText)
    }

    static func normalizeURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") {
            text = "https://" + text
        }
        guard var components = URLComponents(string: text),
              let host = components.host, !host.isEmpty else { return nil }
        components.path = components.path.hasSuffix("/")
            ? String(components.path.dropLast())
            : components.path
        if components.path == "/" { components.path = "" }
        components.query = nil
        components.fragment = nil
        return components.url
    }

    private func probe() async {
        guard let url = normalizedURL else {
            errorText = "Enter a valid server address."
            return
        }
        if url.scheme == "http" && !settings.allowInsecureHTTP {
            errorText = "Plain http:// is disabled. Use https:// or enable the http toggle for local debugging."
            return
        }
        working = true
        errorText = nil
        let result = await APIClient.probeServer(url)
        working = false
        if result.reachable {
            probedURL = url
            serverName = result.serverName
            step = .credentials
            Haptics.success()
        } else {
            errorText = "Server not reachable: \(result.detail ?? "unknown error")"
            Haptics.error()
        }
    }

    private func authenticate() async {
        guard let url = probedURL else { return }
        working = true
        errorText = nil
        let client = APIClient(baseURL: url)
        do {
            let auth: AuthResponse
            switch mode {
            case .pairingCode:
                auth = try await client.pairClaim(PairClaimRequest(
                    code: pairingCode,
                    deviceName: deviceName,
                    platform: "ios"
                ))
            case .password:
                auth = try await client.login(LoginRequest(
                    password: password,
                    deviceName: deviceName,
                    platform: "ios"
                ))
            case .bootstrap:
                auth = try await client.bootstrap(BootstrapRequest(
                    serverName: bootstrapServerName.isEmpty ? nil : bootstrapServerName,
                    password: password
                ))
            }
            KeychainStore.set(url.absoluteString, for: .serverURL)
            await client.setTokens(access: auth.accessToken, refresh: auth.refreshToken)
            Haptics.success()
            await app.adoptClient(client, device: auth.device)
        } catch let error as APIError {
            switch error {
            case .server(_, let code, let message) where code == "owner_exists":
                errorText = "This server already has an owner. Use the password login or a pairing code."
            case .server(_, let code, _) where code == "invalid_code" || code.contains("rate"):
                errorText = "Invalid or expired pairing code. Request a new one and try again."
            case .server(401, _, _):
                errorText = "Wrong password."
            default:
                errorText = error.localizedDescription
            }
            Haptics.error()
        } catch {
            errorText = error.localizedDescription
            Haptics.error()
        }
        working = false
    }

    private func buttonLabel(title: String) -> some View {
        Text(title)
            .font(Theme.body(16, weight: .semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 14))
            .foregroundStyle(Color.black.opacity(0.85))
    }
}
