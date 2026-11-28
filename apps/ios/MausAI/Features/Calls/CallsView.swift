import SwiftUI

/// Call history — GET /api/calls grouped by day. Tapping a row opens the
/// transcript sheet; the toolbar action starts a new call through CallCenter.
struct CallsView: View {
    @EnvironmentObject private var app: AppStateStore
    @EnvironmentObject private var callCenter: CallCenter

    @State private var selectedCall: Call?
    @State private var showCallPicker = false
    @State private var loading = false
    @State private var errorText: String?

    private var groups: [CallGroup] { CallGroup.build(app.calls) }

    var body: some View {
        Group {
            if loading && app.calls.isEmpty {
                VStack {
                    Spacer()
                    ProgressView().tint(Theme.accent)
                    Spacer()
                }
            } else if let errorText, app.calls.isEmpty {
                ErrorState(title: "Could not load calls", message: errorText) {
                    Task { await reload() }
                }
            } else if app.calls.isEmpty {
                EmptyState(
                    icon: "phone",
                    title: "No calls yet",
                    message: "Start a voice call from an agent card, the Home quick action, or the + button."
                )
            } else {
                list
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Calls")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showCallPicker = true
                } label: {
                    Image(systemName: "phone.badge.plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                }
            }
        }
        .sheet(item: $selectedCall) { call in
            CallDetailSheet(call: call)
        }
        .sheet(isPresented: $showCallPicker) {
            AgentPickerSheet(title: "Start call", icon: "phone.fill") { agent in
                showCallPicker = false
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
        .refreshable { await reload() }
        .task { await reloadIfNeeded() }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader(title: group.title, trailing: "\(group.calls.count)")
                        VStack(spacing: 8) {
                            ForEach(group.calls) { call in
                                Button {
                                    selectedCall = call
                                } label: {
                                    CallRow(call: call)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func reloadIfNeeded() async {
        guard app.calls.isEmpty else { return }
        await reload()
    }

    private func reload() async {
        loading = true
        errorText = nil
        await app.loadCalls()
        if app.calls.isEmpty {
            errorText = "No calls returned by the server."
        }
        loading = false
    }
}

// MARK: - Day grouping

struct CallGroup: Identifiable {
    let id: String
    let title: String
    let calls: [Call]

    static func build(_ calls: [Call]) -> [CallGroup] {
        let calendar = Calendar.current
        var buckets: [Date: [Call]] = [:]
        for call in calls {
            let ms = call.startedAt ?? call.answeredAt ?? call.endedAt ?? 0
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: ms / 1000))
            buckets[day, default: []].append(call)
        }
        return buckets
            .sorted { $0.key > $1.key }
            .map { day, items in
                CallGroup(
                    id: String(day.timeIntervalSince1970),
                    title: title(for: day, calendar: calendar),
                    calls: items
                )
            }
    }

    private static func title(for day: Date, calendar: Calendar) -> String {
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return Fmt.shortDate(day.timeIntervalSince1970 * 1000)
    }
}

// MARK: - Call row

struct CallRow: View {
    let call: Call
    var onTap: (() -> Void)? = nil

    @EnvironmentObject private var app: AppStateStore

    private var agent: Agent? {
        guard let id = call.agentId else { return nil }
        return app.agents.first { $0.id == id }
    }

    private var displayName: String {
        call.agentName ?? agent?.displayName ?? "Agent"
    }

    private var avatarUrl: String? {
        call.agentAvatarUrl ?? agent?.avatarUrl
    }

    private var colorHex: String? {
        agent?.color
    }

    private var missed: Bool {
        call.status == .missed || call.status == .declined || call.status == .failed
    }

    private var directionIcon: String {
        call.direction == .incoming ? "arrow.down.left" : "arrow.up.right"
    }

    private var statusText: String {
        switch call.status {
        case .ringing: return call.direction == .incoming ? "Ringing…" : "Calling…"
        case .active: return "In call"
        case .ended: return Fmt.duration(call.durationSec)
        case .missed: return "Missed"
        case .declined: return "Declined"
        case .failed: return "Failed"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Avatar(url: avatarUrl, colorHex: colorHex, name: displayName, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(displayName)
                    .font(Theme.body(15, weight: .semibold))
                    .foregroundStyle(missed ? Theme.danger : Theme.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Image(systemName: directionIcon)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(missed ? Theme.danger : Theme.textTertiary)
                    Text(call.direction == .incoming ? "Incoming" : "Outgoing")
                        .font(Theme.caption())
                        .foregroundStyle(Theme.textTertiary)
                    ChipLabel(text: call.mode.rawValue.capitalized, tint: Theme.gray)
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 4) {
                Text(statusText)
                    .font(Theme.body(13, weight: .semibold))
                    .foregroundStyle(missed ? Theme.danger : (call.status == .active ? Theme.accent : Theme.textSecondary))
                Text(Fmt.clockTime(call.startedAt ?? call.answeredAt))
                    .font(Theme.caption())
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(14)
        .cardStyle()
    }
}

// MARK: - Detail (pushable + sheet content)

/// Full call record with transcript — GET /api/calls/:id. Pushed from
/// HomeView recents and wrapped by CallDetailSheet on the Calls tab.
struct CallDetailView: View {
    let callId: String

    @EnvironmentObject private var app: AppStateStore

    @State private var call: Call?
    @State private var loading = true
    @State private var errorText: String?

    var body: some View {
        Group {
            if loading && call == nil {
                VStack {
                    Spacer()
                    ProgressView().tint(Theme.accent)
                    Spacer()
                }
            } else if let errorText, call == nil {
                ErrorState(title: "Could not load call", message: errorText) {
                    Task { await load() }
                }
            } else if let call {
                content(call)
            } else {
                EmptyState(icon: "phone.slash", title: "Call unavailable", message: "The server returned no record for this call.")
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true
        errorText = nil
        if let cached = app.calls.first(where: { $0.id == callId }) {
            call = cached
        }
        do {
            let fresh = try await app.api?.callDetail(id: callId)
            if let fresh {
                call = fresh
                app.upsertCall(fresh)
            }
        } catch {
            if call == nil {
                errorText = error.localizedDescription
            }
        }
        loading = false
    }

    private func content(_ call: Call) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerCard(call)
                transcriptSection(call)
            }
            .padding(16)
        }
    }

    private func headerCard(_ call: Call) -> some View {
        VStack(spacing: 14) {
            Avatar(url: call.agentAvatarUrl, colorHex: agentColorHex(for: call), name: call.agentName, size: 62)
            VStack(spacing: 4) {
                Text(call.agentName ?? agentName(for: call))
                    .font(Theme.heading(20))
                    .foregroundStyle(Theme.textPrimary)
                HStack(spacing: 8) {
                    Label(call.direction == .incoming ? "Incoming" : "Outgoing", systemImage: call.direction == .incoming ? "arrow.down.left" : "arrow.up.right")
                        .font(Theme.caption())
                        .foregroundStyle(Theme.textSecondary)
                    ChipLabel(text: call.mode.rawValue.capitalized, tint: Theme.gray)
                    statusChip(call)
                }
            }
            VStack(spacing: 8) {
                infoRow("Started", Fmt.shortDate(call.startedAt) + " " + Fmt.clockTime(call.startedAt))
                infoRow("Duration", Fmt.duration(call.durationSec))
                if let reason = call.endReason, !reason.isEmpty {
                    infoRow("Ended", reason)
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .cardStyle()
    }

    private func transcriptSection(_ call: Call) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Transcript", trailing: "\(call.transcript?.count ?? 0) lines")
            if let lines = call.transcript, !lines.isEmpty {
                VStack(spacing: 8) {
                    ForEach(lines) { line in
                        CallTranscriptRow(line: line)
                    }
                }
            } else {
                EmptyState(
                    icon: "text.bubble",
                    title: "No transcript",
                    message: "Lines will appear here during and after the call."
                )
                .cardStyle()
            }
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(Theme.body(13))
                .foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(value)
                .font(Theme.body(13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
        }
        .padding(.horizontal, 16)
    }

    private func statusChip(_ call: Call) -> some View {
        let tint: Color = {
            switch call.status {
            case .active, .ringing: return Theme.accent
            case .missed, .declined, .failed: return Theme.danger
            case .ended: return Theme.gray
            }
        }()
        return ChipLabel(text: call.status.rawValue.capitalized, tint: tint)
    }

    private func agentName(for call: Call) -> String {
        guard let id = call.agentId, let agent = app.agents.first(where: { $0.id == id }) else {
            return "Agent"
        }
        return agent.displayName
    }

    private func agentColorHex(for call: Call) -> String? {
        guard let id = call.agentId, let agent = app.agents.first(where: { $0.id == id }) else {
            return nil
        }
        return agent.color
    }
}

// MARK: - Transcript line

struct CallTranscriptRow: View {
    let line: TranscriptLine

    var body: some View {
        HStack {
            if line.isUser { Spacer(minLength: 44) }
            VStack(alignment: .leading, spacing: 3) {
                Text(line.text ?? "")
                    .font(Theme.body(13.5))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                Text(Fmt.clockTime(line.timestamp))
                    .font(Theme.caption())
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: 300, alignment: .leading)
            .background(bubbleColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            if !line.isUser { Spacer(minLength: 44) }
        }
    }

    private var bubbleColor: Color {
        line.isUser ? Theme.accentSoft : Theme.surface
    }
}

// MARK: - Detail sheet

/// Modal wrapper around CallDetailView (Calls tab row tap).
struct CallDetailSheet: View {
    let call: Call

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CallDetailView(callId: call.id)
                .navigationTitle("Call details")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Close") { dismiss() }
                            .foregroundStyle(Theme.accent)
                    }
                }
        }
        .preferredColorScheme(AppSettings.shared.appearance.colorScheme)
    }
}
