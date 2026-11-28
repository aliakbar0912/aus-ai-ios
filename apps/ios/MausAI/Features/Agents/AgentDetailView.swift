import SwiftUI

/// Agent detail sheet (presented from AgentsView inside a NavigationStack):
/// header + segmented Overview / Conversations / Activity / Settings sections,
/// quick actions (Chat, Call, Interrupt, Mark read) and a guarded danger zone.
struct AgentDetailView: View {
    enum Section: String, CaseIterable, Identifiable {
        case overview
        case conversations
        case activity
        case settings

        var id: String { rawValue }

        var title: String {
            switch self {
            case .overview: return "Overview"
            case .conversations: return "Conversations"
            case .activity: return "Activity"
            case .settings: return "Settings"
            }
        }
    }

    let agentId: String
    let storeAgent: Agent

    @EnvironmentObject private var app: AppStateStore
    @EnvironmentObject private var callCenter: CallCenter
    @Environment(\.dismiss) private var dismiss

    @State private var agent: Agent
    @State private var detail: AgentDetailResponse?
    @State private var section: Section = .overview
    @State private var loading = false
    @State private var loadError: String?
    @State private var showCallSettings = false
    @State private var showModelPicker = false
    @State private var confirmingDelete = false
    @State private var showingCallChoice = false
    @State private var deleting = false
    @State private var voiceDraft = ""
    @State private var liveVoiceDraft = ""
    @State private var notificationsOn = true
    @State private var skills: [JSONValue]?
    @State private var mcpServers: [JSONValue]?

    init(agentId: String, storeAgent: Agent) {
        self.agentId = agentId
        self.storeAgent = storeAgent
        _agent = State(initialValue: storeAgent)
    }

    private var isBusy: Bool {
        agent.busy == true || agent.activity == .working
    }

    /// The server only exposes deletion as a passthrough; when the overview
    /// payload carries an explicit capability flag we honor it, otherwise the
    /// attempt is allowed and a rejection is surfaced as a banner.
    private var canDelete: Bool {
        if let flag = detail?.overview?["canDelete"]?.boolValue { return flag }
        if let flag = detail?.overview?["deletable"]?.boolValue { return flag }
        return true
    }

    var body: some View {
        VStack(spacing: 14) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    actionsRow
                    sectionPicker
                    sectionContent
                }
                .padding(16)
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(agent.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { dismiss() }
                    .font(Theme.body(15, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
        }
        .task { await loadDetail() }
        .task(id: section) {
            if section == .settings {
                if skills == nil { skills = try? await app.api?.agentSkills(id: agentId) }
                if mcpServers == nil { mcpServers = try? await app.api?.agentMcpServers(id: agentId) }
            }
        }
        .sheet(isPresented: $showCallSettings) {
            CallSettingsSheet(agentId: agentId, agentName: agent.displayName)
        }
        .sheet(isPresented: $showModelPicker) {
            ModelPickerSheet(current: agent.model) { option in
                Task { await applyModel(option) }
            }
        }
        .confirmationDialog(
            "Call \(agent.displayName)",
            isPresented: $showingCallChoice,
            titleVisibility: .visible
        ) {
            Button("You call the agent") {
                Task { await startCall() }
            }
            Button("Agent calls you") {
                Task { await requestAgentCall() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Start a live voice call, or ask the agent to call you back.")
        }
        .confirmationDialog(
            "Delete \(agent.displayName)?",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete agent", role: .destructive) {
                Task { await deleteAgent() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The agent and its conversation thread will be removed from the server. This cannot be undone.")
        }
    }

    // MARK: - Header + actions

    private var header: some View {
        HStack(spacing: 14) {
            Avatar(
                url: agent.avatarUrl,
                colorHex: agent.color,
                name: agent.displayName,
                size: 58,
                showRing: agent.activity == .working
            )
            VStack(alignment: .leading, spacing: 5) {
                Text(agent.displayName)
                    .font(Theme.heading(20))
                    .foregroundStyle(Theme.textPrimary)
                if !agent.subtitle.isEmpty {
                    Text(agent.subtitle)
                        .font(Theme.body(13))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                }
                HStack(spacing: 8) {
                    ActivityBadge(activity: agent.activity)
                    if let model = agent.model?.display, !model.isEmpty {
                        ChipLabel(text: model, tint: Theme.gray)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    private var actionsRow: some View {
        HStack(spacing: 10) {
            actionButton(title: "Chat", icon: "bubble.left.fill", tint: Theme.accent) {
                openChat()
            }
            actionButton(title: "Call", icon: "phone.fill", tint: Theme.accent) {
                showingCallChoice = true
            }
            if isBusy {
                actionButton(title: "Interrupt", icon: "stop.fill", tint: Theme.danger) {
                    Task { await interrupt() }
                }
            }
            actionButton(title: "Mark read", icon: "envelope.open", tint: Theme.accent) {
                Task { await app.markAgentRead(agentId: agentId) }
            }
        }
    }

    private func actionButton(title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: {
            Haptics.tap()
            action()
        }) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.border.opacity(0.6), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var sectionPicker: some View {
        Picker("Section", selection: $section) {
            ForEach(Section.allCases) { item in
                Text(item.title).tag(item)
            }
        }
        .pickerStyle(.segmented)
    }

    // MARK: - Sections

    @ViewBuilder private var sectionContent: some View {
        switch section {
        case .overview: overviewSection
        case .conversations: conversationsSection
        case .activity: activitySection
        case .settings: settingsSection
        }
    }

    private var overviewSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let description = agent.description, !description.isEmpty {
                infoCard(title: "About") {
                    Text(description)
                        .font(Theme.body(13.5))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            if let soul = detail?.overview?["soul"]?.stringValue, !soul.isEmpty {
                infoCard(title: "Soul") {
                    Text(soul)
                        .font(Theme.body(13))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            infoCard(title: "Details") {
                VStack(spacing: 8) {
                    detailRow("Last interaction", agent.lastInteractionAt.map { Fmt.relative($0) } ?? "—")
                    detailRow("Model", agent.model?.display ?? "—")
                    if let approvalMode = agent.approvalMode, !approvalMode.isEmpty {
                        detailRow("Approvals", approvalMode)
                    }
                    detailRow("Unread", agent.unread.map { "\($0)" } ?? "0")
                    detailRow("Tasks", "\(agent.tasks?.count ?? 0)")
                }
            }
            if !usageRows.isEmpty {
                infoCard(title: "Usage") {
                    VStack(spacing: 8) {
                        ForEach(usageRows, id: \.0) { key, value in
                            detailRow(key, value)
                        }
                    }
                }
            }
            if loadError != nil && detail == nil {
                Text(loadError ?? "")
                    .font(Theme.body(12.5))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }

    private var usageRows: [(String, String)] {
        guard let usage = detail?.overview?["usage"]?.objectValue else { return [] }
        return usage.keys.sorted().compactMap { key -> (String, String)? in
            guard let value = usage[key] else { return nil }
            switch value {
            case .string(let string): return (key, string)
            case .number(let number):
                return (key, number == number.rounded() ? String(Int(number)) : String(format: "%.2f", number))
            case .bool(let bool): return (key, bool ? "yes" : "no")
            default: return nil
            }
        }
    }

    private var conversationsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let threadId = agent.threadId, !threadId.isEmpty {
                NavigationLink {
                    ConversationView(
                        threadId: threadId,
                        agentId: agent.id,
                        agentName: agent.displayName,
                        avatarUrl: agent.avatarUrl,
                        colorHex: agent.color
                    )
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(Theme.accentSoft)
                                .frame(width: 36, height: 36)
                            Image(systemName: "bubble.left.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.accent)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Conversation")
                                .font(Theme.body(14, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                            Text("Open the chat thread with \(agent.displayName)")
                                .font(Theme.caption())
                                .foregroundStyle(Theme.textSecondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .padding(14)
                    .cardStyle()
                }
                .buttonStyle(.plain)
            } else {
                EmptyState(icon: "bubble.left.and.bubble.right", title: "No thread yet", message: "This agent has no conversation thread.")
                    .cardStyle()
            }

            SectionHeader(title: "Tasks", trailing: "\(agent.tasks?.count ?? 0)")
            if (agent.tasks ?? []).isEmpty {
                Text("No tasks recorded.")
                    .font(Theme.body(12.5))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 8) {
                    ForEach(agent.tasks ?? []) { task in
                        taskRow(task)
                    }
                }
            }
        }
    }

    private func taskRow(_ task: AgentTaskItem) -> some View {
        Button {
            openChat()
        } label: {
            HStack(spacing: 10) {
                StatusDot(status: taskDotStatus(task), size: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.displayTitle)
                        .font(Theme.body(13.5, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if let status = task.status ?? task.state {
                            Text(status)
                                .font(Theme.caption())
                                .foregroundStyle(Theme.textTertiary)
                        }
                        Text(Fmt.relative(task.at))
                            .font(Theme.caption())
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(12)
            .cardStyle()
        }
        .buttonStyle(.plain)
    }

    private func taskDotStatus(_ task: AgentTaskItem) -> StatusDot.Status {
        let state = (task.status ?? task.state ?? "").lowercased()
        if state.contains("error") || state.contains("fail") { return .offline }
        if state.contains("done") || state.contains("complete") { return .online }
        if state.contains("run") || state.contains("active") { return .warning }
        return .neutral
    }

    private var activitySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            let liveFeed = app.activity.filter { $0.threadId != nil && $0.threadId == agent.threadId }
            if !liveFeed.isEmpty {
                SectionHeader(title: "Live")
                VStack(spacing: 8) {
                    ForEach(liveFeed.prefix(30)) { entry in
                        ActivityRow(
                            entry: entry,
                            agent: agent,
                            onTap: {},
                            onAnswer: { option in
                                Task { await app.answerActivityCard(entry: entry, option: option) }
                            }
                        )
                    }
                }
            }

            if let log = detail?.activity, !log.isEmpty {
                SectionHeader(title: "Log")
                VStack(spacing: 8) {
                    ForEach(log) { entry in
                        HStack(alignment: .top, spacing: 10) {
                            Text(Fmt.clockTime(entry.at))
                                .font(Theme.mono(11))
                                .foregroundStyle(Theme.textTertiary)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.displayText)
                                    .font(Theme.body(13))
                                    .foregroundStyle(Theme.textPrimary)
                                if let kind = entry.kind, !kind.isEmpty {
                                    ChipLabel(text: kind, tint: Theme.gray)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .cardStyle()
                    }
                }
            }

            if liveFeed.isEmpty && (detail?.activity?.isEmpty ?? true) {
                EmptyState(
                    icon: "dot.radiowaves.left.and.right",
                    title: "No activity",
                    message: "Events for this agent will appear here."
                )
                .cardStyle()
            }
        }
    }

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Model
            Button {
                showModelPicker = true
            } label: {
                settingsRow(icon: "cpu", title: "Model", value: agent.model?.display ?? "—", chevron: true)
            }
            .buttonStyle(.plain)

            // Voice preferences (string ids are editable, complex payloads read-only)
            if voiceIsString {
                settingsRow(icon: "waveform", title: "Voice") {
                    TextField("voice id", text: $voiceDraft)
                        .font(Theme.mono(12))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                        .onSubmit { Task { await patchVoice(kind: "voice", draft: voiceDraft) } }
                } trailing: {
                    if voiceDraft != currentVoiceString {
                        Button("Save") {
                            Task { await patchVoice(kind: "voice", draft: voiceDraft) }
                        }
                        .font(Theme.caption())
                        .foregroundStyle(Theme.accent)
                    }
                }
            } else if let voice = pretty(agent.voice) {
                settingsRow(icon: "waveform", title: "Voice", value: voice, chevron: false)
            }

            if liveVoiceIsString {
                settingsRow(icon: "waveform.badge.magnifyingglass", title: "Live voice") {
                    TextField("voice id", text: $liveVoiceDraft)
                        .font(Theme.mono(12))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                        .onSubmit { Task { await patchVoice(kind: "liveVoice", draft: liveVoiceDraft) } }
                } trailing: {
                    if liveVoiceDraft != currentLiveVoiceString {
                        Button("Save") {
                            Task { await patchVoice(kind: "liveVoice", draft: liveVoiceDraft) }
                        }
                        .font(Theme.caption())
                        .foregroundStyle(Theme.accent)
                    }
                }
            } else if let liveVoice = pretty(agent.liveVoice) {
                settingsRow(icon: "waveform.badge.magnifyingglass", title: "Live voice", value: liveVoice, chevron: false)
            }

            // Notifications
            Toggle(isOn: $notificationsOn) {
                Label("Notifications", systemImage: "bell")
                    .font(Theme.body(14, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
            }
            .tint(Theme.accent)
            .padding(14)
            .cardStyle()
            .onChange(of: notificationsOn) { _, newValue in
                Task { await patchNotifications(newValue) }
            }

            // Skills
            infoCard(title: "Skills") {
                if let skills {
                    if skills.isEmpty {
                        Text("No skills reported.")
                            .font(Theme.body(12.5))
                            .foregroundStyle(Theme.textTertiary)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(skills.indices, id: \.self) { index in
                                passthroughRow(label: Self.label(for: skills[index]),
                                               detail: Self.sublabel(for: skills[index]))
                            }
                        }
                    }
                } else {
                    ProgressView().tint(Theme.accent)
                }
            }

            // MCP servers
            infoCard(title: "MCP servers") {
                if let mcpServers {
                    if mcpServers.isEmpty {
                        Text("No MCP servers configured.")
                            .font(Theme.body(12.5))
                            .foregroundStyle(Theme.textTertiary)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(mcpServers.indices, id: \.self) { index in
                                passthroughRow(label: Self.label(for: mcpServers[index]),
                                               detail: Self.sublabel(for: mcpServers[index]))
                            }
                        }
                    }
                } else {
                    ProgressView().tint(Theme.accent)
                }
            }

            // Call settings
            Button {
                showCallSettings = true
            } label: {
                settingsRow(icon: "slider.horizontal.3", title: "Call settings", value: "Quiet hours · duration · modes", chevron: true)
            }
            .buttonStyle(.plain)

            // Danger zone
            if canDelete {
                Button(role: .destructive) {
                    confirmingDelete = true
                } label: {
                    Label("Delete agent", systemImage: "trash")
                        .font(Theme.body(14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Theme.dangerSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(Theme.danger)
                }
                .buttonStyle(.plain)
                .disabled(deleting)
            }
        }
    }

    private func settingsRow(
        icon: String,
        title: String,
        value: String,
        chevron: Bool
    ) -> some View {
        settingsRow(icon: icon, title: title) {
            Text(value)
                .font(Theme.body(13))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        } trailing: {
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }

    private func settingsRow<Content: View, Trailing: View>(
        icon: String,
        title: String,
        @ViewBuilder content: () -> Content,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 24)
            Text(title)
                .font(Theme.body(14, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 8)
            content()
            trailing()
        }
        .padding(14)
        .cardStyle()
    }

    private func infoCard(title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: title)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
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

    private func passthroughRow(label: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(Theme.body(13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(Theme.caption())
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Voice / notification drafts

    private var voiceIsString: Bool {
        guard let voice = agent.voice else { return false }
        if case .string = voice { return true }
        return false
    }

    private var liveVoiceIsString: Bool {
        guard let liveVoice = agent.liveVoice else { return false }
        if case .string = liveVoice { return true }
        return false
    }

    private var currentVoiceString: String {
        if let voice = agent.voice, case .string(let value) = voice { return value }
        return ""
    }

    private var currentLiveVoiceString: String {
        if let liveVoice = agent.liveVoice, case .string(let value) = liveVoice { return value }
        return ""
    }

    private func pretty(_ value: JSONValue?) -> String? {
        guard let value, !value.isEmptyPayload else { return nil }
        guard let data = try? JSONEncoder().encode(value),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text.count > 80 ? String(text.prefix(80)) + "…" : text
    }

    private func syncVoiceDrafts() {
        voiceDraft = currentVoiceString
        liveVoiceDraft = currentLiveVoiceString
    }

    private func syncNotificationDraft() {
        switch agent.notifications {
        case .bool(let value):
            notificationsOn = value
        case .object(let object):
            switch object["enabled"] ?? object["on"] {
            case .bool(let value): notificationsOn = value
            default: notificationsOn = true
            }
        default:
            notificationsOn = true
        }
    }

    // MARK: - Actions & patches

    private func loadDetail() async {
        loading = true
        defer { loading = false }
        do {
            let response = try await app.api?.agentDetail(id: agentId)
            detail = response
            if let fresh = response?.agent {
                agent = fresh
            }
            syncNotificationDraft()
            syncVoiceDrafts()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func openChat() {
        guard let threadId = agent.threadId, !threadId.isEmpty else {
            app.pushBanner(BannerData(title: "No thread", message: "This agent has no conversation thread yet.", tone: .warning, threadId: nil))
            return
        }
        dismiss()
        app.openThread(agent: agent)
    }

    private func startCall() async {
        do {
            try await callCenter.startOutgoing(agent: agent, mode: app.voiceConfig?.mode)
        } catch {
            app.pushBanner(BannerData(title: "Call failed", message: error.localizedDescription, tone: .danger, threadId: nil))
        }
    }

    /// Asks the agent to call the user back. The incoming ring arrives over
    /// the WebSocket and surfaces through CallKit + the in-app incoming-call
    /// UI — no Apple push key required while the app is connected.
    private func requestAgentCall() async {
        do {
            _ = try await app.api?.requestAgentCall(agentId: agentId, reason: "Requested from agent screen")
            Haptics.tap()
            app.pushBanner(BannerData(title: "Call requested", message: "\(agent.displayName) will call you shortly.", tone: .info, threadId: nil))
        } catch {
            app.pushBanner(BannerData(title: "Could not request call", message: error.localizedDescription, tone: .danger, threadId: nil))
        }
    }

    private func interrupt() async {
        do {
            try await app.api?.interruptAgent(id: agentId)
            Haptics.warning()
        } catch {
            app.pushBanner(BannerData(title: "Interrupt failed", message: error.localizedDescription, tone: .danger, threadId: nil))
        }
    }

    private func applyModel(_ option: ModelOption) async {
        defer { showModelPicker = false }
        do {
            let updated = try await app.api?.patchAgent(
                id: agentId,
                body: .object(["model": .string(option.model ?? option.displayName)])
            )
            if let updated {
                agent = updated
            }
            Haptics.success()
        } catch {
            app.pushBanner(BannerData(title: "Model change failed", message: error.localizedDescription, tone: .danger, threadId: nil))
        }
    }

    private func patchVoice(kind: String, draft: String) async {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let updated = try await app.api?.patchAgent(
                id: agentId,
                body: .object([kind: .string(trimmed)])
            )
            if let updated {
                agent = updated
            }
            syncVoiceDrafts()
            Haptics.success()
        } catch {
            app.pushBanner(BannerData(title: "Could not update voice", message: error.localizedDescription, tone: .danger, threadId: nil))
        }
    }

    private func patchNotifications(_ on: Bool) async {
        // Skip the redundant PATCH fired when the toggle is synced from the
        // server value after load.
        guard on != derivedNotificationsOn(agent.notifications) else { return }
        do {
            let updated = try await app.api?.patchAgent(
                id: agentId,
                body: .object(["notifications": .bool(on)])
            )
            if let updated {
                agent = updated
            }
        } catch {
            notificationsOn.toggle()
            app.pushBanner(BannerData(title: "Could not update notifications", message: error.localizedDescription, tone: .danger, threadId: nil))
        }
    }

    private func derivedNotificationsOn(_ value: JSONValue?) -> Bool {
        switch value {
        case .bool(let bool):
            return bool
        case .object(let object):
            switch object["enabled"] ?? object["on"] {
            case .bool(let bool): return bool
            default: return true
            }
        default:
            return true
        }
    }

    private func deleteAgent() async {
        deleting = true
        defer { deleting = false }
        do {
            try await app.api?.deleteAgent(id: agentId)
            Haptics.success()
            await app.loadAgents()
            dismiss()
        } catch {
            app.pushBanner(BannerData(
                title: "Delete unavailable",
                message: "The server rejected agent deletion: \(error.localizedDescription)",
                tone: .danger,
                threadId: nil
            ))
        }
    }

    // MARK: - Passthrough labels

    private static func label(for value: JSONValue) -> String {
        if case .string(let string) = value { return string }
        return value["name"]?.stringValue
            ?? value["id"]?.stringValue
            ?? value["title"]?.stringValue
            ?? "—"
    }

    private static func sublabel(for value: JSONValue) -> String? {
        value["description"]?.stringValue
            ?? value["command"]?.stringValue
            ?? value["url"]?.stringValue
    }
}

// MARK: - Model picker

/// GET /api/models → instance/model catalog; selection PATCHes the agent.
struct ModelPickerSheet: View {
    let current: AgentModel?
    let onSelect: (ModelOption) -> Void

    @EnvironmentObject private var app: AppStateStore
    @Environment(\.dismiss) private var dismiss

    @State private var instances: [ModelInstance] = []
    @State private var loading = true
    @State private var errorText: String?

    private var currentModel: String? { current?.model ?? current?.instanceId }

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    VStack {
                        Spacer()
                        ProgressView().tint(Theme.accent)
                        Spacer()
                    }
                } else if let errorText, instances.isEmpty {
                    ErrorState(title: "Could not load models", message: errorText) {
                        Task { await load() }
                    }
                } else if instances.isEmpty {
                    EmptyState(icon: "cpu", title: "No models", message: "The server exposes no model instances.")
                } else {
                    list
                }
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Choose model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(Theme.accent)
                }
            }
            .task { await load() }
        }
        .preferredColorScheme(AppSettings.shared.appearance.colorScheme)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(instances) { instance in
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader(title: instance.displayName)
                        VStack(spacing: 8) {
                            ForEach(instance.models ?? []) { option in
                                modelRow(option)
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func modelRow(_ option: ModelOption) -> some View {
        Button {
            onSelect(option)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.displayName)
                        .font(Theme.body(14, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if let effort = option.effort {
                        Text("effort: \(effort)")
                            .font(Theme.caption())
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                Spacer(minLength: 0)
                if isSelected(option) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.accent)
                }
            }
            .padding(12)
            .cardStyle()
        }
        .buttonStyle(.plain)
    }

    private func isSelected(_ option: ModelOption) -> Bool {
        option.key == currentModel || option.model == current?.model
    }

    private func load() async {
        defer { loading = false }
        do {
            instances = try await app.api?.models() ?? []
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }
}
