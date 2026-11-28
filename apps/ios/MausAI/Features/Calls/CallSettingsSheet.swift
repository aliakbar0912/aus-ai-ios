import SwiftUI

/// Per-agent call settings form — PATCH /api/agents/:id/call-settings.
/// The contract has no GET for these values, so the form pre-fills from the
/// local draft mirror in AppSettings (saved after every successful PATCH).
struct CallSettingsSheet: View {
    let agentId: String
    var agentName: String? = nil

    @EnvironmentObject private var app: AppStateStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    @State private var allowed = true
    @State private var quietHoursOn = false
    @State private var quietStart = CallSettingsSheet.time(hours: 22, minutes: 0)
    @State private var quietEnd = CallSettingsSheet.time(hours: 7, minutes: 0)
    @State private var maxDurationMinutes = 30
    @State private var selectedModes: Set<Call.Mode> = [.bridge, .native]
    @State private var maxAttempts = 3
    @State private var backoffMinutes = 5
    @State private var saving = false
    @State private var loadedDraft = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Voice calls") {
                    Toggle(isOn: $allowed) {
                        Label("Allowed", systemImage: "phone.badge.checkmark")
                    }
                }

                Section("Quiet hours") {
                    Toggle(isOn: $quietHoursOn) {
                        Label("Enabled", systemImage: "moon.zzz")
                    }
                    if quietHoursOn {
                        DatePicker(
                            "Starts",
                            selection: $quietStart,
                            displayedComponents: .hourAndMinute
                        )
                        DatePicker(
                            "Ends",
                            selection: $quietEnd,
                            displayedComponents: .hourAndMinute
                        )
                    }
                }

                Section("Duration") {
                    Stepper(
                        "Max duration: \(maxDurationMinutes) min",
                        value: $maxDurationMinutes,
                        in: 1...180,
                        step: 5
                    )
                }

                Section("Call modes") {
                    ForEach(Call.Mode.allCases, id: \.self) { mode in
                        Toggle(isOn: modeBinding(mode)) {
                            Label(modeLabel(mode), systemImage: modeIcon(mode))
                        }
                    }
                }

                Section("Retry policy") {
                    Stepper(
                        "Max attempts: \(maxAttempts)",
                        value: $maxAttempts,
                        in: 1...10
                    )
                    Stepper(
                        "Backoff between attempts: \(backoffMinutes) min",
                        value: $backoffMinutes,
                        in: 0...60,
                        step: 1
                    )
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .listRowBackground(Theme.surface)
            .tint(Theme.accent)
            .navigationTitle("Call settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(Theme.accent)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if saving {
                        ProgressView().tint(Theme.accent)
                    } else {
                        Button("Save") {
                            Task { await save() }
                        }
                        .font(Theme.body(15, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    }
                }
            }
            .task { prefillIfNeeded() }
        }
        .preferredColorScheme(AppSettings.shared.appearance.colorScheme)
    }

    // MARK: - Data

    private func prefillIfNeeded() {
        guard !loadedDraft else { return }
        loadedDraft = true
        guard let draft = settings.draft(for: agentId) else { return }
        allowed = draft.allowed ?? true
        if let quiet = draft.quietHours {
            quietHoursOn = true
            quietStart = Self.parseHHMM(quiet.start) ?? quietStart
            quietEnd = Self.parseHHMM(quiet.end) ?? quietEnd
        }
        if let seconds = draft.maxDurationSec {
            maxDurationMinutes = max(1, seconds / 60)
        }
        if let modes = draft.modes {
            let parsed = modes.compactMap(Call.Mode.init(rawValue:))
            if !parsed.isEmpty {
                selectedModes = Set(parsed)
            }
        }
        if let retry = draft.retry {
            maxAttempts = retry.maxAttempts ?? maxAttempts
            backoffMinutes = retry.backoffMin ?? backoffMinutes
        }
    }

    private func save() async {
        let body = CallSettingsRequest(
            allowed: allowed,
            quietHours: quietHoursOn
                ? QuietHours(start: Self.hhmm(quietStart), end: Self.hhmm(quietEnd))
                : nil,
            maxDurationSec: maxDurationMinutes * 60,
            modes: Call.Mode.allCases.filter { selectedModes.contains($0) }.map(\.rawValue),
            retry: RetryPolicy(maxAttempts: maxAttempts, backoffMin: backoffMinutes)
        )
        saving = true
        defer { saving = false }
        do {
            try await app.api?.patchCallSettings(agentId: agentId, body: body)
            settings.saveDraft(body, for: agentId)
            Haptics.success()
            dismiss()
        } catch {
            Haptics.error()
            app.pushBanner(BannerData(
                title: "Could not save call settings",
                message: error.localizedDescription,
                tone: .danger,
                threadId: nil
            ))
        }
    }

    private func modeBinding(_ mode: Call.Mode) -> Binding<Bool> {
        Binding(
            get: { selectedModes.contains(mode) },
            set: { on in
                if on {
                    selectedModes.insert(mode)
                } else if selectedModes.count > 1 {
                    selectedModes.remove(mode)
                }
            }
        )
    }

    private func modeLabel(_ mode: Call.Mode) -> String {
        switch mode {
        case .native: return "Native live session"
        case .bridge: return "Bridge (server audio)"
        case .livekit: return "LiveKit room"
        }
    }

    private func modeIcon(_ mode: Call.Mode) -> String {
        switch mode {
        case .native: return "iphone"
        case .bridge: return "arrow.left.arrow.right"
        case .livekit: return "dot.radiowaves.left.and.right"
        }
    }

    // MARK: - HH:MM helpers

    private static let hhmmFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static func time(hours: Int, minutes: Int) -> Date {
        Calendar.current.date(bySettingHour: hours, minute: minutes, second: 0, of: Date()) ?? Date()
    }

    static func parseHHMM(_ value: String) -> Date? {
        let parts = value.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else { return nil }
        return time(hours: parts[0], minutes: parts[1])
    }

    static func hhmm(_ date: Date) -> String {
        hhmmFormatter.string(from: date)
    }
}
