import MarkdownUI
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - List entry model

/// One row in the thread: the message plus its local delivery state
/// (optimistic sends start `.pending` and settle to `.sent`/`.failed`).
struct ChatEntry: Identifiable, Equatable {
    enum Delivery: Equatable {
        case pending
        case sent
        case failed
    }

    var id: String
    var message: Message
    var delivery: Delivery
}

// MARK: - View model

/// Chat screen state: paged history, optimistic sends, WS streaming
/// (patch accumulation → settled replacement), card answers and interrupts.
@MainActor
final class ConversationViewModel: ObservableObject {
    let threadId: String

    @Published private(set) var entries: [ChatEntry] = []
    @Published private(set) var loadingInitial = true
    @Published private(set) var loadingOlder = false
    @Published private(set) var hasMoreOlder = true
    @Published private(set) var awaitingReply = false
    @Published private(set) var answeringCardIds: Set<String> = []
    @Published var initialError: String?

    /// Set once on appear from AppStateStore (the client is created after
    /// this object because StateObject initializers cannot read the environment).
    var api: APIClient?
    /// Base URL of the server, captured for resolving relative attachment
    /// and markdown-image URLs.
    private(set) var baseURL: URL?

    private var didStartLoading = false
    private var oldestLoadedId: String?
    private var historyIds: Set<String> = []

    var isStreaming: Bool {
        awaitingReply || entries.contains { $0.message.streaming == true }
    }

    init(threadId: String) {
        self.threadId = threadId
    }

    /// Called on appear; safe to call repeatedly.
    func configure(_ client: APIClient?) async {
        guard api == nil else { return }
        api = client
        baseURL = await client?.baseURL
    }

    // MARK: - History

    func loadInitialIfNeeded() async {
        guard !didStartLoading else { return }
        didStartLoading = true
        await loadInitial()
    }

    func loadInitial() async {
        guard let api else {
            initialError = "Not connected to a server yet."
            loadingInitial = false
            return
        }
        do {
            let page = try await api.messages(threadId: threadId, before: nil, limit: 50)
            let messages = page.messages.map(normalize)
            entries = messages.map { ChatEntry(id: $0.id, message: $0, delivery: .sent) }
            historyIds = Set(messages.map(\.id))
            oldestLoadedId = messages.first?.id
            hasMoreOlder = page.hasMore ?? (page.messages.count >= 50)
            initialError = nil
        } catch {
            initialError = error.localizedDescription
        }
        loadingInitial = false
    }

    /// Prepends the previous page (infinite scroll up). The `before` cursor is
    /// the oldest message id already loaded.
    func loadOlder() async {
        guard hasMoreOlder, !loadingOlder, !loadingInitial, let api, let oldest = oldestLoadedId else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        do {
            let page = try await api.messages(threadId: threadId, before: oldest, limit: 50)
            let fresh = page.messages.map(normalize).filter { !historyIds.contains($0.id) }
            guard !fresh.isEmpty else {
                hasMoreOlder = false
                return
            }
            entries.insert(contentsOf: fresh.map { ChatEntry(id: $0.id, message: $0, delivery: .sent) }, at: 0)
            for message in fresh { historyIds.insert(message.id) }
            oldestLoadedId = fresh.first?.id
            hasMoreOlder = page.hasMore ?? (page.messages.count >= 50)
        } catch {
            // Transient failure: keep the current position; the next scroll
            // attempt or pull-to-refresh retries.
        }
    }

    // MARK: - Sending

    /// Optimistic send: inserts the user bubble + a placeholder bot bubble
    /// (in-bubble typing dots), then POSTs `{ text, sendId }`. Streaming
    /// patches adopt the placeholder and settle it with the final message.
    func send(text: String, attachments: [Attachment]? = nil) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || attachments?.isEmpty == false else { return }
        let sendAt = Date().timeIntervalSince1970 * 1000
        let sendId = UUID().uuidString
        let optimistic = Message(
            id: sendId,
            threadId: threadId,
            role: .user,
            kind: "message",
            text: trimmed.isEmpty ? nil : text,
            attachments: attachments,
            at: sendAt,
            streaming: false
        )
        entries.append(ChatEntry(id: sendId, message: optimistic, delivery: .pending))
        entries.append(Self.placeholderBot(sendId: sendId, threadId: threadId))
        awaitingReply = true

        guard let api else {
            markSendFailed(id: sendId)
            return
        }
        do {
            _ = try await api.sendMessage(threadId: threadId, body: SendMessageRequest(text: trimmed, sendId: sendId))
            markDelivery(id: sendId, delivery: .sent)

            // Do not rely exclusively on WebSocket delivery. Some deployments
            // accept the POST successfully but miss/delay the live OMB frame.
            // Reconcile the latest server history until the assistant reply
            // appears, so the chat updates without leaving and reopening it.
            // WebSocket is the primary live path. Poll briefly as a fallback,
            // but stop as soon as a streamed patch/settled event resolves it.
            for _ in 0..<24 {
                if Task.isCancelled || !awaitingReply { break }
                let receivedReply = await syncLatestMessages(sendId: sendId, text: trimmed, sentAt: sendAt)
                if receivedReply { break }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            if entries.contains(where: { $0.id == "pending-\\(sendId)" && ($0.message.text ?? "").isEmpty }) {
                entries.removeAll { $0.id == "pending-\\(sendId)" }
                awaitingReply = false
            }
        } catch {
            markSendFailed(id: sendId)
        }
    }

    /// Fetches the newest page and merges it into the live thread without
    /// replacing optimistic bubbles or duplicating messages already streamed.
    private func syncLatestMessages(sendId: String, text: String, sentAt: Double) async -> Bool {
        guard let api else { return false }
        do {
            let page = try await api.messages(threadId: threadId, before: nil, limit: 50)
            let serverMessages = page.messages.map(normalize)
            var receivedReply = false

            for message in serverMessages {
                if message.role == .user {
                    if let index = entries.firstIndex(where: {
                        $0.message.role == .user &&
                        $0.message.text == message.text &&
                        ($0.id == sendId || abs(($0.message.at ?? sentAt) - sentAt) < 120_000)
                    }) {
                        // Keep the local row identity stable while replacing
                        // the optimistic payload with the server message.
                        entries[index].message = message
                        entries[index].delivery = .sent
                    } else if !entries.contains(where: { $0.id == message.id }) {
                        entries.append(ChatEntry(id: message.id, message: message, delivery: .sent))
                    }
                } else {
                    let messageTime = message.at ?? 0
                    // API versions differ: some return Unix seconds, others ms.
                    let messageTimeMs = messageTime < 10_000_000_000 ? messageTime * 1_000 : messageTime
                    let isNewMessage = !historyIds.contains(message.id)
                    if isNewMessage || messageTimeMs >= sentAt - 5_000 {
                        receivedReply = true
                    }
                    if let index = entries.firstIndex(where: { $0.id == message.id || $0.message.id == message.id }) {
                        entries[index].message = message
                        entries[index].delivery = .sent
                    } else {
                        if let placeholder = entries.lastIndex(where: {
                            $0.message.role != .user && $0.id.hasPrefix("pending-") &&
                            ($0.message.text ?? "").isEmpty
                        }) {
                            entries.remove(at: placeholder)
                        }
                        entries.append(ChatEntry(id: message.id, message: message, delivery: .sent))
                    }
                }
                historyIds.insert(message.id)
            }

            if receivedReply {
                entries.removeAll {
                    $0.id == "pending-\\(sendId)" && ($0.message.text ?? "").isEmpty
                }
                awaitingReply = false
            }
            return receivedReply
        } catch {
            return false
        }
    }

    private static func placeholderBot(sendId: String, threadId: String) -> ChatEntry {
        ChatEntry(
            id: "pending-\(sendId)",
            message: Message(
                id: "pending-\(sendId)",
                threadId: threadId,
                role: .bot,
                kind: "message",
                at: Date().timeIntervalSince1970 * 1000,
                streaming: true
            ),
            delivery: .sent
        )
    }

    /// Send failure: flip the user bubble to failed and drop the placeholder
    /// bot bubble — but only while it still has no streamed content.
    private func markSendFailed(id: String) {
        markDelivery(id: id, delivery: .failed)
        if let index = entries.lastIndex(where: {
            $0.message.role == .bot && $0.id.hasPrefix("pending-") && ($0.message.text ?? "").isEmpty
        }) {
            entries.remove(at: index)
        }
        awaitingReply = false
    }

    func retry(entryId: String) async {
        guard let index = entries.firstIndex(where: { $0.id == entryId }),
              let text = entries[index].message.text, !text.isEmpty else { return }
        entries[index].delivery = .pending
        awaitingReply = true
        guard let api else {
            entries[index].delivery = .failed
            awaitingReply = false
            return
        }
        do {
            _ = try await api.sendMessage(
                threadId: threadId,
                body: SendMessageRequest(text: text, sendId: UUID().uuidString)
            )
            entries[index].delivery = .sent
        } catch {
            entries[index].delivery = .failed
            awaitingReply = false
        }
    }

    /// Approval card tap → POST /api/conversations/:threadId/cards/:messageId.
    func answerCard(messageId: String, option: String) async {
        guard let api else { return }
        answeringCardIds.insert(messageId)
        defer { answeringCardIds.remove(messageId) }
        do {
            try await api.answerCard(threadId: threadId, messageId: messageId, option: option)
            if let index = entries.firstIndex(where: { $0.message.id == messageId }) {
                var message = entries[index].message
                message.card?.answered = true
                entries[index].message = message
            }
        } catch {
            // Buttons stay enabled so the user can answer again.
        }
    }

    /// Toolbar interrupt — POST /api/agents/:id/interrupt.
    func interrupt(agentId: String?) async {
        guard let agentId else { return }
        try? await api?.interruptAgent(id: agentId)
        awaitingReply = false
    }

    // MARK: - Live WS frames (routed from AppStateStore.chatEvents)

    func handle(event: ChatEvent) {
        switch event {
        case .patch(let threadId, let itemId, let chunk):
            guard threadId == self.threadId, !chunk.isEmpty else { return }
            applyPatch(itemId: itemId, chunk: chunk)
        case .settled(let threadId, let message, let itemId):
            guard threadId == self.threadId else { return }
            applySettled(message: normalize(message), itemId: itemId)
        }
    }

    private func applyPatch(itemId: String, chunk: String) {
        if let index = entries.firstIndex(where: { $0.id == itemId || $0.message.id == itemId }) {
            var message = entries[index].message
            message.text = (message.text ?? "") + chunk
            message.streaming = true
            entries[index].message = message
            awaitingReply = false
            return
        }
        // Adopt the optimistic placeholder for this response, or start a new
        // streaming bubble when the agent begins talking unprompted.
        if let index = entries.lastIndex(where: { $0.message.role == .bot && $0.id.hasPrefix("pending-") }) {
            var message = entries[index].message
            message.id = itemId
            message.text = chunk
            message.streaming = true
            entries[index].message = message
        } else {
            let streaming = Message(
                id: itemId,
                threadId: threadId,
                role: .bot,
                kind: "message",
                text: chunk,
                at: Date().timeIntervalSince1970 * 1000,
                streaming: true
            )
            entries.append(ChatEntry(id: itemId, message: streaming, delivery: .sent))
        }
        awaitingReply = false
    }

    private func applySettled(message: Message, itemId: String?) {
        if message.role == .user {
            // Echo of an optimistic bubble: reconcile by content so we do not
            // end up with a duplicated user row.
            if let index = entries.firstIndex(where: {
                $0.delivery == .pending && $0.message.role == .user && $0.message.text == message.text
            }) {
                entries[index].message = message
                entries[index].delivery = .sent
                historyIds.insert(message.id)
            }
            return
        }

        let streamingId = itemId ?? message.id
        if let index = entries.firstIndex(where: {
            ($0.id == streamingId || $0.message.id == streamingId) && $0.message.streaming == true
        }) {
            // Preserve the row's original identity so streaming updates and
            // history pagination cannot make SwiftUI discard/recreate it.
            let stableId = entries[index].id
            entries[index] = ChatEntry(id: stableId, message: message, delivery: .sent)
            historyIds.insert(message.id)
        } else if let index = entries.firstIndex(where: { $0.id == message.id || $0.message.id == message.id }) {
            entries[index].message = message
        } else {
            // Settled without patches: replace the unanswered placeholder.
            if let index = entries.lastIndex(where: { $0.message.role == .bot && $0.id.hasPrefix("pending-") }) {
                entries.remove(at: index)
            }
            entries.append(ChatEntry(id: message.id, message: message, delivery: .sent))
            historyIds.insert(message.id)
        }
        awaitingReply = false
    }

    // MARK: - Helpers

    private func markDelivery(id: String, delivery: ChatEntry.Delivery) {
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries[index].delivery = delivery
        }
    }

    /// Rewrites server-relative attachment URLs to absolute so the auth image
    /// pipeline can fetch them.
    private func normalize(_ message: Message) -> Message {
        guard let attachments = message.attachments, !attachments.isEmpty else { return message }
        var copy = message
        copy.attachments = attachments.map { attachment in
            guard let resolved = resolve(attachment.url) else { return attachment }
            return Attachment(kind: attachment.kind, url: resolved, mime: attachment.mime, name: attachment.name)
        }
        return copy
    }

    private func resolve(_ raw: String) -> String? {
        if let url = URL(string: raw), url.scheme != nil { return raw }
        guard let base = baseURL?.absoluteString else { return nil }
        let trimmedBase = base.hasSuffix("/") ? String(base.dropLast()) : base
        return raw.hasPrefix("/") ? trimmedBase + raw : trimmedBase + "/" + raw
    }
}

// MARK: - Conversation screen

/// Flagship chat screen. Presented full-screen from RootView (`chatRequest`)
/// or pushed from ConversationsListView / AgentDetailView.
struct ConversationView: View {
    private static let bottomAnchor = "maus-thread-bottom"

    let threadId: String
    let agentId: String?
    let agentName: String
    let avatarUrl: String?
    let colorHex: String?

    init(summary: ConversationSummary) {
        self.init(
            threadId: summary.threadId,
            agentId: summary.agentId,
            agentName: summary.agentName ?? summary.title ?? "Conversation",
            avatarUrl: summary.agentAvatarUrl,
            colorHex: nil
        )
    }

    init(
        threadId: String,
        agentId: String? = nil,
        agentName: String,
        avatarUrl: String? = nil,
        colorHex: String? = nil
    ) {
        self.threadId = threadId
        self.agentId = agentId
        self.agentName = agentName
        self.avatarUrl = avatarUrl
        self.colorHex = colorHex
        _vm = StateObject(wrappedValue: ConversationViewModel(threadId: threadId))
    }

    @EnvironmentObject private var app: AppStateStore
    @Environment(\.dismiss) private var dismiss

    @StateObject private var vm: ConversationViewModel
    @State private var draft = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var uploading = false
    @State private var scrolledId: String?
    @FocusState private var composerFocused: Bool
    @State private var showNewConversationPicker = false

    /// Agent id resolved for the interrupt endpoint.
    private var resolvedAgentId: String? {
        agentId ?? app.conversations.first { $0.threadId == threadId }?.agentId
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !uploading
    }

    var body: some View {
        content
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(agentName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .onReceive(app.chatEvents) { event in
                vm.handle(event: event)
            }
            .onAppear { app.setFocusedThread(threadId) }
            .onDisappear { app.setFocusedThread(nil) }
            .task {
                await vm.configure(app.api)
                await vm.loadInitialIfNeeded()
                if let resolvedAgentId {
                    await app.markAgentRead(agentId: resolvedAgentId)
                }
            }
            .sheet(isPresented: $showNewConversationPicker) {
                AgentPickerSheet(title: "New conversation", icon: "square.and.pencil") { agent in
                    showNewConversationPicker = false
                    // Swaps the full-screen cover to the picked agent's thread.
                    app.openThread(agent: agent)
                }
            }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if vm.loadingInitial {
            VStack {
                Spacer()
                ProgressView().tint(Theme.accent)
                Spacer()
            }
        } else if let error = vm.initialError, vm.entries.isEmpty {
            ErrorState(title: "Could not load messages", message: error) {
                Task { await vm.loadInitial() }
            }
        } else {
            thread
        }
    }

    private var thread: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if vm.loadingOlder {
                    ProgressView().tint(Theme.accent)
                        .padding(.vertical, 8)
                } else if vm.hasMoreOlder {
                    // Appears on screen when the user scrolls to the top and
                    // triggers the previous page load.
                    Color.clear
                        .frame(height: 1)
                        .onAppear { Task { await vm.loadOlder() } }
                }

                ForEach(vm.entries.filter { !$0.message.isInternalDigestNotice }) { entry in
                    MessageBubble(
                        entry: entry,
                        agentName: agentName,
                        agentAvatarUrl: avatarUrl,
                        agentColorHex: colorHex,
                        answering: vm.answeringCardIds.contains(entry.message.id),
                        markdownBaseURL: vm.baseURL,
                        onCardOption: { option in
                            Task { await vm.answerCard(messageId: entry.message.id, option: option) }
                        },
                        onRetry: entry.delivery == .failed
                            ? { Task { await vm.retry(entryId: entry.id) } }
                            : nil
                    )
                    .id(entry.id)
                }

                Color.clear
                    .frame(height: 4)
                    .id(Self.bottomAnchor)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
        }
        .defaultScrollAnchor(.bottom)
        .scrollPosition(id: $scrolledId)
        // Keep the composer and viewport stable while the keyboard is visible.
        .scrollDismissesKeyboard(.never)
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .overlay(alignment: .bottomTrailing) { jumpButton }
        .onChange(of: vm.entries) { _, _ in
            // Also observe text mutations: streaming tokens update an existing
            // row without changing the array count.
            autoscrollIfNeeded()
        }
        .onChange(of: composerFocused) { _, focused in
            guard focused, isNearBottom else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 120_000_000)
                autoscrollIfNeeded()
            }
        }
    }

    // MARK: Composer

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            PhotosPicker(selection: $photoItem, matching: .images) {
                Group {
                    if uploading {
                        ProgressView()
                            .tint(Theme.accent)
                            .frame(width: 22, height: 22)
                    } else {
                        Image(systemName: "paperclip")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .frame(width: 38, height: 38)
                .background(Theme.surfaceAlt, in: Circle())
            }
            .disabled(uploading)

            TextField("Message", text: $draft, axis: .vertical)
                .font(Theme.body(15))
                .lineLimit(1...6)
                .focused($composerFocused)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .submitLabel(.send)
                .onSubmit { submitDraft() }

            Button(action: submitDraft) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(canSend ? Theme.accent : Theme.textTertiary)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(Theme.surface)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.border.opacity(0.6))
                .frame(height: 1)
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await uploadAndSend(item) }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if vm.isStreaming {
                Button {
                    Task { await vm.interrupt(agentId: resolvedAgentId) }
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.danger)
                }
            }
            Button {
                showNewConversationPicker = true
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
            }
        }
    }

    // MARK: Scroll-to-bottom

    @ViewBuilder private var jumpButton: some View {
        if let current = scrolledId, current != Self.bottomAnchor {
            Button {
                withAnimation(.spring(duration: 0.3)) {
                    scrolledId = Self.bottomAnchor
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                    .frame(width: 38, height: 38)
                    .background(Theme.surface, in: Circle())
                    .overlay(Circle().strokeBorder(Theme.border, lineWidth: 1))
                    .shadow(color: .black.opacity(0.28), radius: 10, y: 3)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 14)
            .padding(.bottom, 78)
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
        }
    }

    private var isNearBottom: Bool {
        scrolledId == nil || scrolledId == Self.bottomAnchor || scrolledId == vm.entries.last?.id
    }

    private func autoscrollIfNeeded() {
        guard isNearBottom else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            scrolledId = Self.bottomAnchor
        }
    }

    // MARK: Actions

    private func submitDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !uploading else { return }
        draft = ""
        Haptics.send()
        Task {
            await vm.send(text: text)
        }
    }

    /// Attachment flow: PhotosPicker → POST /api/attachments (multipart,
    /// bearer) → send the returned URL as a markdown image link (the message
    /// contract carries only `{ text, sendId }`), with the optimistic bubble
    /// rendering the attachment natively.
    private func uploadAndSend(_ item: PhotosPickerItem) async {
        guard let api = app.api else {
            app.pushBanner(BannerData(title: "Upload failed", message: "Not connected to a server.", tone: .danger, threadId: nil))
            photoItem = nil
            return
        }
        uploading = true
        defer {
            uploading = false
            photoItem = nil
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                throw APIError.network("Could not read the selected photo.")
            }
            let mime = item.supportedContentTypes.first?.preferredMIMEType ?? "image/jpeg"
            let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            let fileName = "photo-\(Int(Date().timeIntervalSince1970)).\(ext)"

            let upload = try await api.uploadAttachment(data: data, fileName: fileName, mime: mime)
            let absolute = await api.attachmentURL(upload.url)
            let link = "![\(fileName)](\(absolute?.absoluteString ?? upload.url))"

            let caption = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = caption.isEmpty ? link : "\(caption)\n\n\(link)"
            draft = ""
            Haptics.send()
            await vm.send(
                text: text,
                attachments: [Attachment(kind: "image", url: absolute?.absoluteString ?? upload.url, mime: mime, name: fileName)]
            )
        } catch {
            app.pushBanner(BannerData(title: "Upload failed", message: error.localizedDescription, tone: .danger, threadId: nil))
        }
    }
}

// MARK: - Message bubble

struct MessageBubble: View {
    let entry: ChatEntry
    let agentName: String
    let agentAvatarUrl: String?
    let agentColorHex: String?
    var answering: Bool = false
    var markdownBaseURL: URL?
    let onCardOption: (String) -> Void
    var onRetry: (() -> Void)?

    var body: some View {
        if entry.message.role == .user {
            userBubble
        } else {
            botBubble
        }
    }

    private var userBubbleShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 6, topTrailingRadius: 18, style: .continuous)
    }

    private var botBubbleShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 6, bottomTrailingRadius: 18, topTrailingRadius: 18, style: .continuous)
    }

    // MARK: User (right, accent-tinted)

    private var userBubble: some View {
        HStack(alignment: .bottom, spacing: 0) {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 4) {
                VStack(alignment: .leading, spacing: 8) {
                    if let attachments = entry.message.attachments, !attachments.isEmpty {
                        attachmentsView(attachments)
                    }
                    if let text = entry.message.text, !text.isEmpty {
                        if let link = Self.standaloneImageLink(in: text) {
                            AuthenticatedImage(url: link, cornerRadius: 12)
                                .frame(maxWidth: 240)
                                .frame(height: 170)
                        } else {
                            Text(text)
                                .font(Theme.body(15))
                                .foregroundStyle(Theme.textPrimary)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Theme.accentSoft, in: userBubbleShape)
                .overlay(userBubbleShape.strokeBorder(Theme.accent.opacity(0.25), lineWidth: 1))

                footer
            }
        }
        .contextMenu { contextMenu }
    }

    // MARK: Bot (left, surface)

    private var botBubble: some View {
        HStack(alignment: .top, spacing: 8) {
            Avatar(url: agentAvatarUrl, colorHex: agentColorHex, name: agentName, size: 30)
            VStack(alignment: .leading, spacing: 4) {
                bubbleContent
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(maxWidth: 320, alignment: .leading)
                    .background(Theme.surface, in: botBubbleShape)
                    .overlay(botBubbleShape.strokeBorder(Theme.border.opacity(0.7), lineWidth: 1))

                Text(Fmt.clockTime(entry.message.at))
                    .font(Theme.caption())
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.leading, 4)
            }
            Spacer(minLength: 48)
        }
        .contextMenu { contextMenu }
    }

    @ViewBuilder private var bubbleContent: some View {
        let message = entry.message

        if let activity = message.activity {
            ActivityChip(info: activity)
            if let spoken = activity.spoken, !spoken.isEmpty {
                Text(spoken)
                    .font(Theme.body(14))
                    .foregroundStyle(Theme.textSecondary)
            }
        }

        if let card = message.card, let options = card.options, !options.isEmpty {
            ApprovalCard(card: card, busy: answering, onOption: onCardOption)
        }

        if let attachments = message.attachments, !attachments.isEmpty {
            attachmentsView(attachments)
        }

        if let text = message.text, !text.isEmpty {
            if message.streaming == true {
                MarkdownMessage(text: text + " ▍", baseURL: markdownBaseURL)
            } else {
                MarkdownMessage(text: text, baseURL: markdownBaseURL)
            }
        } else if message.streaming == true,
                  message.card == nil,
                  message.activity == nil,
                  message.attachments?.isEmpty != false {
            TypingIndicator()
        }
    }

    // MARK: Shared pieces

    @ViewBuilder private func attachmentsView(_ attachments: [Attachment]) -> some View {
        let images = attachments.filter { $0.isImage }
        let files = attachments.filter { !$0.isImage }
        ForEach(images) { attachment in
            if let url = URL(string: attachment.url) {
                AuthenticatedImage(url: url, cornerRadius: 12)
                    .frame(maxWidth: 240)
                    .frame(height: 170)
            }
        }
        ForEach(files) { attachment in
            HStack(spacing: 10) {
                Image(systemName: "doc.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(attachment.name ?? "File")
                        .font(Theme.body(13, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if let mime = attachment.mime {
                        Text(mime)
                            .font(Theme.caption())
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    @ViewBuilder private var footer: some View {
        HStack(spacing: 6) {
            switch entry.delivery {
            case .pending:
                ProgressView()
                    .controlSize(.mini)
                    .tint(Theme.textTertiary)
                Text("Sending")
                    .font(Theme.caption())
                    .foregroundStyle(Theme.textTertiary)
            case .failed:
                Button {
                    onRetry?()
                } label: {
                    Label("Failed · Tap to retry", systemImage: "arrow.clockwise")
                        .font(Theme.caption())
                        .foregroundStyle(Theme.danger)
                }
                .buttonStyle(.plain)
            case .sent:
                Text(Fmt.clockTime(entry.message.at))
                    .font(Theme.caption())
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }

    @ViewBuilder private var contextMenu: some View {
        if let text = entry.message.text, !text.isEmpty {
            Button {
                UIPasteboard.general.string = text
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
        }
        if entry.delivery == .failed {
            Button {
                onRetry?()
            } label: {
                Label("Retry", systemImage: "arrow.clockwise")
            }
        }
    }

    /// Detects a user message that is just a markdown image (how photo
    /// attachments are persisted by the server), so history renders the
    /// picture instead of raw markdown.
    static func standaloneImageLink(in text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("!["),
              trimmed.hasSuffix(")"),
              let closeBracket = trimmed.firstIndex(of: "]"),
              trimmed.index(after: closeBracket) < trimmed.endIndex,
              trimmed[trimmed.index(after: closeBracket)] == "(" else { return nil }
        let urlString = String(trimmed[trimmed.index(closeBracket, offsetBy: 2)..<trimmed.index(before: trimmed.endIndex)])
        guard let url = URL(string: urlString), url.scheme != nil else { return nil }
        return url
    }
}

// MARK: - Markdown rendering

/// Bot message body rendered with the MarkdownUI package (headings, lists,
/// links, tables and fenced code blocks).
struct MarkdownMessage: View {
    let text: String
    var baseURL: URL?

    var body: some View {
        Markdown(text, baseURL: baseURL)
            .markdownImageProvider(MausImageProvider())
            .markdownBlockStyle(\.codeBlock) { configuration in
                configuration.label
                    .markdownTextStyle {
                        FontSize(12.5)
                        ForegroundColor(Theme.textPrimary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Theme.border.opacity(0.7), lineWidth: 1)
                    )
            }
            .markdownTextStyle(\.code) {
                FontSize(13)
                ForegroundColor(Theme.accent)
            }
            .textSelection(.enabled)
    }
}

/// Loads markdown images through the bearer-auth pipeline (same-origin
/// attachment URLs are auth-scoped; external URLs download anonymously).
struct MausImageProvider: ImageProvider {
    func makeImage(url: URL?) -> some View {
        if let url {
            AuthenticatedImage(url: url, cornerRadius: 10)
                .frame(maxWidth: 260)
                .frame(height: 170)
        } else {
            ShimmerPlaceholder()
        }
    }
}

// MARK: - Approval card

/// `Message.card` — option buttons answered through
/// POST /api/conversations/:threadId/cards/:messageId.
struct ApprovalCard: View {
    let card: OptionCard
    var busy: Bool = false
    let onOption: (String) -> Void

    private var options: [String] {
        (card.options ?? []).filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.amber)
                Text(card.title ?? "Approval requested")
                    .font(Theme.body(14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
            }
            if let subtitle = card.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(Theme.body(12.5))
                    .foregroundStyle(Theme.textSecondary)
            }
            if options.isEmpty {
                EmptyView()
            } else if card.answered == true {
                Label("Responded", systemImage: "checkmark.circle.fill")
                    .font(Theme.caption())
                    .foregroundStyle(Theme.accent)
            } else {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                    spacing: 8
                ) {
                    ForEach(options, id: \.self) { option in
                        Button {
                            onOption(option)
                        } label: {
                            Text(option)
                                .font(Theme.body(13, weight: .semibold))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(background(for: option), in: Capsule())
                                .foregroundStyle(foreground(for: option))
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                    }
                }
            }
        }
        .padding(12)
        .background(Theme.amberSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.amber.opacity(0.35), lineWidth: 1)
        )
    }

    private var allowOption: String? {
        if let allowKey = card.allowKey, options.contains(allowKey) { return allowKey }
        return options.first { $0.lowercased() == "allow" || $0.lowercased() == "approve" }
    }

    private func background(for option: String) -> Color {
        option == allowOption ? Theme.accent : Theme.surfaceAlt
    }

    private func foreground(for option: String) -> Color {
        option == allowOption ? Color.black.opacity(0.85) : Theme.textPrimary
    }
}

// MARK: - Activity chip

/// Tool activity lines (`message.kind == "activity"` / `Message.activity`).
struct ActivityChip: View {
    let info: ActivityInfo

    private var stateStatus: StatusDot.Status {
        let state = (info.state ?? "").lowercased()
        if state.contains("error") || state.contains("fail") { return .offline }
        if state.contains("done") || state.contains("complete") || state.contains("success") { return .online }
        return .warning
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.accent)
            Text(info.tool ?? "Activity")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            if let state = info.state, !state.isEmpty {
                StatusDot(status: stateStatus, size: 7)
                Text(state)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.surfaceAlt, in: Capsule())
    }
}

// MARK: - Typing indicator

/// Three bouncing dots shown while the agent is streaming a reply.
struct TypingIndicator: View {
    @State private var animating = false

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Theme.textSecondary)
                    .frame(width: 7, height: 7)
                    .scaleEffect(animating ? 1.0 : 0.5)
                    .opacity(animating ? 1.0 : 0.4)
                    .animation(
                        .easeInOut(duration: 0.45)
                            .repeatForever(autoreverses: true)
                            .delay(Double(index) * 0.16),
                        value: animating
                    )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onAppear { animating = true }
    }
}


// MARK: - Internal transcript filtering

/// OpenMausBot may persist internal turn-digest notices in the transcript.
/// These are runtime diagnostics, not assistant replies, and should never
/// appear as chat bubbles in the iOS client.
private extension Message {
    var isInternalDigestNotice: Bool {
        let normalizedText = (text ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let normalizedKind = (kind ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalizedKind == "digest"
            || normalizedText.contains("no tool activity observed in this turn")
    }
}
