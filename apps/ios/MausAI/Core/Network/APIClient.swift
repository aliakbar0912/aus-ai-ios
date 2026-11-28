import Foundation

enum APIError: Error, LocalizedError, Sendable {
    case network(String)
    case server(status: Int, code: String, message: String)
    case decoding(String)
    case notConfigured
    case unauthorized

    var errorDescription: String? {
        switch self {
        case .network(let detail):
            return "Network error: \(detail)"
        case .server(_, let code, let message):
            return code.isEmpty ? message : "\(code): \(message)"
        case .decoding(let detail):
            return "Unexpected server response: \(detail)"
        case .notConfigured:
            return "Not connected to a MAUS server yet."
        case .unauthorized:
            return "Session expired. Sign in again."
        }
    }

    var isAuthFailure: Bool {
        if case .unauthorized = self { return true }
        if case .server(let status, let code, _) = self {
            return status == 401 || code == "refresh_reuse"
        }
        return false
    }
}

/// The single HTTP entry point of the app. An actor so token refresh cannot
/// race: concurrent requests that hit a 401 share one refresh round-trip, then
/// retry exactly once.
actor APIClient {
    let baseURL: URL
    private(set) var accessToken: String?
    private(set) var refreshToken: String?

    private let session: URLSession
    private var refreshTask: Task<String, Error>?

    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    init(baseURL: URL, accessToken: String? = nil, refreshToken: String? = nil) {
        self.baseURL = baseURL
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    var isAuthenticated: Bool { accessToken != nil || refreshToken != nil }

    /// WebSocket endpoint derived from the REST base URL
    /// (https → wss, http → ws, base path preserved, default path `/ws`).
    var webSocketURL: URL? {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.scheme = (baseURL.scheme == "http") ? "ws" : "wss"
        var path = components?.path ?? ""
        if path.hasSuffix("/") { path.removeLast() }
        components?.path = path + "/ws"
        return components?.url
    }

    func setTokens(access: String, refresh: String) {
        accessToken = access
        refreshToken = refresh
        KeychainStore.set(access, for: .accessToken)
        KeychainStore.set(refresh, for: .refreshToken)
    }

    func clearTokens() {
        accessToken = nil
        refreshToken = nil
        refreshTask = nil
        KeychainStore.delete(.accessToken)
        KeychainStore.delete(.refreshToken)
    }

    /// Token used by the WebSocket `hello` frame. Refreshes first if only a
    /// refresh token is present (should not normally happen).
    func currentAccessToken() async -> String? {
        if accessToken == nil, refreshToken != nil {
            _ = try? await refreshTokens()
        }
        return accessToken
    }

    // MARK: - Core transport

    private func perform(
        method: String,
        path: String,
        query: [String: String] = [:],
        body: Data? = nil,
        contentType: String? = nil,
        authenticated: Bool = true,
        retried: Bool = false
    ) async throws -> (Data, Int) {
        guard let url = Self.buildURL(base: baseURL, path: path, query: query) else {
            throw APIError.network("Invalid URL for \(path)")
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        if let body {
            request.setValue(contentType ?? "application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("\(body.count)", forHTTPHeaderField: "Content-Length")
        }
        if authenticated, let token = accessToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw APIError.network(error.localizedDescription)
        } catch {
            throw APIError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw APIError.network("Non-HTTP response")
        }
        let status = http.statusCode

        // Automatic 401 → refresh once → retry.
        if status == 401 && authenticated && !retried && refreshToken != nil {
            _ = try await refreshTokens()
            return try await perform(
                method: method, path: path, query: query, body: body,
                contentType: contentType, authenticated: authenticated, retried: true
            )
        }

        guard (200...299).contains(status) else {
            throw Self.makeError(status: status, data: data)
        }
        return (data, status)
    }

    private static func makeError(status: Int, data: Data) -> APIError {
        if let body = try? JSONDecoder().decode(APIErrorBody.self, from: data), body.error.code.isEmpty == false {
            return .server(status: status, code: body.error.code, message: body.error.message)
        }
        // Backend may return a bare message string for some errors.
        if let message = try? JSONDecoder().decode(String.self, from: data), !message.isEmpty {
            return .server(status: status, code: "", message: message)
        }
        if let wrapped = try? JSONDecoder().decode([String: String].self, from: data),
           let message = wrapped["message"] ?? wrapped["error"] {
            return .server(status: status, code: "", message: message)
        }
        return .server(status: status, code: "", message: "HTTP \(status)")
    }

    private static func buildURL(base: URL, path: String, query: [String: String]) -> URL? {
        let basePath = base.path.hasSuffix("/") ? String(base.path.dropLast()) : base.path
        let fullPath = basePath + path
        var components = URLComponents()
        components.scheme = base.scheme
        components.host = base.host
        components.port = base.port
        components.path = fullPath
        if !query.isEmpty {
            components.queryItems = query
                .sorted { $0.key < $1.key }
                .map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return components.url
    }

    // MARK: - Token refresh

    private func refreshTokens() async throws -> String {
        if let running = refreshTask {
            return try await running.value
        }
        guard let refresh = refreshToken else {
            throw APIError.unauthorized
        }
        let task = Task<String, Error> { [weak self] in
            guard let self else { throw APIError.notConfigured }
            let body = try JSONEncoder().encode(RefreshRequest(refreshToken: refresh))
            let (data, status) = try await self.performRawNoRetry(
                method: "POST", path: "/api/auth/refresh", body: body, authenticated: false
            )
            guard (200...299).contains(status) else {
                throw Self.makeError(status: status, data: data)
            }
            let pair = try JSONDecoder().decode(AuthResponse.self, from: data)
            await self.setTokens(access: pair.accessToken, refresh: pair.refreshToken)
            return pair.accessToken
        }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            return try await task.value
        } catch {
            // Rotated-token reuse (or expiry) kills the whole family.
            if error.isAPIAuthFailure {
                await clearTokens()
                throw APIError.unauthorized
            }
            throw error
        }
    }

    /// Raw transport that never triggers the 401-refresh path (used by refresh itself).
    private func performRawNoRetry(
        method: String,
        path: String,
        body: Data?,
        authenticated: Bool
    ) async throws -> (Data, Int) {
        try await perform(
            method: method, path: path, body: body,
            authenticated: authenticated, retried: true
        )
    }

    // MARK: - Typed conveniences

    func get<T: Decodable>(_ path: String, query: [String: String] = [:]) async throws -> T {
        let (data, _) = try await perform(method: "GET", path: path, query: query)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decoding("\(path): \(error.localizedDescription)")
        }
    }

    func post<T: Decodable>(_ path: String, body: some Encodable) async throws -> T {
        let (data, _) = try await perform(method: "POST", path: path, body: encoder.encode(body))
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decoding("\(path): \(error.localizedDescription)")
        }
    }

    func postVoid(_ path: String, body: some Encodable) async throws {
        _ = try await perform(method: "POST", path: path, body: encoder.encode(body))
    }

    func postVoid(_ path: String) async throws {
        _ = try await perform(method: "POST", path: path, body: nil)
    }

    func postJSONVoid(_ path: String, json: JSONValue?) async throws {
        let body: Data?
        if let json, !json.isEmptyPayload {
            body = try encodeJSON(json)
        } else {
            body = nil
        }
        _ = try await perform(method: "POST", path: path, body: body)
    }

    func postJSON<T: Decodable>(_ path: String, json: JSONValue?) async throws -> T {
        let body = (json.flatMap { try? encodeJSON($0) })
        let (data, _) = try await perform(method: "POST", path: path, body: body)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decoding("\(path): \(error.localizedDescription)")
        }
    }

    func patch<T: Decodable>(_ path: String, body: some Encodable) async throws -> T {
        let (data, _) = try await perform(method: "PATCH", path: path, body: encoder.encode(body))
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decoding("\(path): \(error.localizedDescription)")
        }
    }

    func patchVoid(_ path: String, body: some Encodable) async throws {
        _ = try await perform(method: "PATCH", path: path, body: encoder.encode(body))
    }

    func patchJSON<T: Decodable>(_ path: String, json: JSONValue?) async throws -> T {
        let (data, _) = try await perform(method: "PATCH", path: path, body: json.flatMap { try? encodeJSON($0) })
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decoding("\(path): \(error.localizedDescription)")
        }
    }

    func putVoid(_ path: String, body: some Encodable) async throws {
        _ = try await perform(method: "PUT", path: path, body: encoder.encode(body))
    }

    func putJSONVoid(_ path: String, json: JSONValue?) async throws {
        _ = try await perform(method: "PUT", path: path, body: json.flatMap { try? encodeJSON($0) })
    }

    func delete(_ path: String) async throws {
        _ = try await perform(method: "DELETE", path: path)
    }

    /// DELETE with a JSON body (e.g. agent deletion passthrough `{confirm: true}`).
    func deleteJSON(_ path: String, json: JSONValue) async throws {
        _ = try await perform(method: "DELETE", path: path, body: encodeJSON(json))
    }

    private func encodeJSON(_ value: JSONValue) throws -> Data {
        let wrapper = JSONValueEnvelope(value: value)
        return try encoder.encode(wrapper)
    }

    private struct JSONValueEnvelope: Encodable {
        let value: JSONValue
        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(value)
        }
    }

    // MARK: - Attachments

    /// Resolves a possibly-relative attachment path against the server base URL.
    func attachmentURL(_ pathOrURL: String) -> URL? {
        if let url = URL(string: pathOrURL), url.scheme != nil {
            return url
        }
        return Self.buildURL(base: baseURL, path: pathOrURL, query: [:])
    }

    /// GET with bearer auth when the URL belongs to the server (attachments are
    /// auth-scoped per contract); anonymous otherwise.
    func authorizedRequest(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        let sameHost = url.host == baseURL.host && url.port == baseURL.port
        if sameHost, let token = accessToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    func downloadData(from url: URL) async throws -> Data {
        let (data, response) = try await session.data(for: authorizedRequest(for: url))
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw APIError.network("Attachment download failed")
        }
        return data
    }

    /// Multipart upload → `POST /api/attachments` → `{ id, url }`.
    func uploadAttachment(data: Data, fileName: String, mime: String) async throws -> AttachmentUploadResponse {
        let boundary = "maus-\(UUID().uuidString)"
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(fileName)\"\r\n".utf8))
        body.append(Data("Content-Type: \(mime)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let (payload, _) = try await perform(
            method: "POST", path: "/api/attachments", body: body,
            contentType: "multipart/form-data; boundary=\(boundary)"
        )
        do {
            return try decoder.decode(AttachmentUploadResponse.self, from: payload)
        } catch {
            throw APIError.decoding("attachment upload: \(error.localizedDescription)")
        }
    }

    // MARK: - Welcome / reachability probe

    /// Used by the Welcome flow before any credentials exist: any HTTP status
    /// below 500 (401 included) proves a MAUS backend lives at the URL.
    static func probeServer(_ base: URL) async -> ServerProbe {
        guard let url = buildURL(base: base, path: "/api/auth/session", query: [:]) else {
            return ServerProbe(reachable: false, serverName: nil, detail: "Invalid URL")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return ServerProbe(reachable: false, serverName: nil, detail: "Non-HTTP response")
            }
            if (200..<500).contains(http.statusCode) {
                let name = (try? JSONDecoder().decode(SessionResponse.self, from: data))?.server?.name
                return ServerProbe(reachable: true, serverName: name, detail: nil)
            }
            return ServerProbe(reachable: false, serverName: nil, detail: "HTTP \(http.statusCode)")
        } catch let error as URLError {
            return ServerProbe(reachable: false, serverName: nil, detail: error.localizedDescription)
        } catch {
            return ServerProbe(reachable: false, serverName: nil, detail: error.localizedDescription)
        }
    }

    // MARK: - Contract endpoints

    // Auth & devices
    func bootstrap(_ request: BootstrapRequest) async throws -> AuthResponse {
        try await post("/api/auth/bootstrap", body: request)
    }

    func login(_ request: LoginRequest) async throws -> AuthResponse {
        try await post("/api/auth/login", body: request)
    }

    func pairClaim(_ request: PairClaimRequest) async throws -> AuthResponse {
        try await post("/api/devices/pair/claim", body: request)
    }

    func logout(refreshToken: String) async throws {
        try? await postVoid("/api/auth/logout", body: LogoutRequest(refreshToken: refreshToken))
    }

    func session() async throws -> SessionResponse {
        try await get("/api/auth/session")
    }

    func devices() async throws -> [DeviceInfo] {
        try await get("/api/devices")
    }

    func deleteDevice(id: String) async throws {
        try await delete("/api/devices/\(id)")
    }

    func registerPush(_ request: PushRegistrationRequest) async throws {
        try await postVoid("/api/devices/me/push", body: request)
    }

    func pushStatus() async throws -> PushStatus {
        try await get("/api/push/status")
    }

    // Overview
    func overview() async throws -> OverviewResponse {
        try await get("/api/overview")
    }

    // Agents
    func agents() async throws -> [Agent] {
        try await get("/api/agents", query: ["includeTasks": "1"])
    }

    func agentDetail(id: String) async throws -> AgentDetailResponse {
        try await get("/api/agents/\(id)")
    }

    func patchAgent(id: String, body: JSONValue) async throws -> Agent {
        try await patchJSON("/api/agents/\(id)", json: body)
    }

    func interruptAgent(id: String) async throws {
        try await postVoid("/api/agents/\(id)/interrupt")
    }

    func markAgentRead(id: String) async throws {
        try await postVoid("/api/agents/\(id)/read")
    }

    func agentSkills(id: String) async throws -> [JSONValue] {
        try await get("/api/agents/\(id)/skills")
    }

    func agentMcpServers(id: String) async throws -> [JSONValue] {
        try await get("/api/agents/\(id)/mcp-servers")
    }

    func models() async throws -> [ModelInstance] {
        try await get("/api/models")
    }

    /// Deletion is passthrough and only works when OMB supports it (400 otherwise).
    func deleteAgent(id: String) async throws {
        try await deleteJSON("/api/agents/\(id)", json: .object(["confirm": .bool(true)]))
    }

    func patchCallSettings(agentId: String, body: CallSettingsRequest) async throws {
        try await patchVoid("/api/agents/\(agentId)/call-settings", body: body)
    }

    // Conversations & messages
    func conversations() async throws -> [ConversationSummary] {
        try await get("/api/conversations")
    }

    func messages(threadId: String, before: String?, limit: Int = 50) async throws -> MessagesPage {
        var query = ["limit": String(limit)]
        if let before { query["before"] = before }
        return try await get("/api/conversations/\(threadId)/messages", query: query)
    }

    func sendMessage(threadId: String, body: SendMessageRequest) async throws -> SendMessageResponse {
        try await post("/api/conversations/\(threadId)/messages", body: body)
    }

    func answerCard(threadId: String, messageId: String, option: String) async throws {
        try await postVoid("/api/conversations/\(threadId)/cards/\(messageId)", body: CardAnswerRequest(option: option))
    }

    func respond(threadId: String, body: RespondRequest) async throws {
        try await postVoid("/api/conversations/\(threadId)/respond", body: body)
    }

    func search(query: String) async throws -> SearchResponse {
        try await get("/api/search", query: ["q": query])
    }

    // Calls
    func createCall(_ request: CreateCallRequest) async throws -> CreateCallResponse {
        try await post("/api/calls", body: request)
    }

    /// Asks an agent to call the user back (bot-initiated incoming call).
    /// The ring arrives over the WebSocket; CallKit surfaces the native UI.
    func requestAgentCall(agentId: String, reason: String? = nil) async throws -> CreateCallResponse {
        struct Body: Encodable, Sendable { var agentId: String; var reason: String? }
        return try await post("/api/calls/request", body: Body(agentId: agentId, reason: reason))
    }

    func answerCall(id: String) async throws -> AnswerCallResponse {
        try await post("/api/calls/\(id)/answer", body: OptionalEmptyBody())
    }

    func declineCall(id: String) async throws -> Call {
        try await post("/api/calls/\(id)/decline", body: OptionalEmptyBody())
    }

    func endCall(id: String, reason: String?) async throws -> Call {
        try await post("/api/calls/\(id)/end", body: EndCallRequest(reason: reason))
    }

    func calls(limit: Int = 50, agentId: String? = nil) async throws -> [Call] {
        var query = ["limit": String(limit)]
        if let agentId { query["agentId"] = agentId }
        return try await get("/api/calls", query: query)
    }

    func callDetail(id: String) async throws -> Call {
        try await get("/api/calls/\(id)")
    }

    // Voice
    func voiceConfig() async throws -> VoiceConfig {
        try await get("/api/voice/config")
    }

    func updateVoiceConfig(_ request: UpdateVoiceConfigRequest) async throws {
        try await putVoid("/api/voice/config", body: request)
    }

    func ttsPreview(_ request: TtsPreviewRequest) async throws -> TtsPreviewResponse {
        try await post("/api/voice/tts/preview", body: request)
    }

    // Notifications
    func notifications(limit: Int = 50) async throws -> [NotificationItem] {
        try await get("/api/notifications", query: ["limit": String(limit)])
    }

    func markNotificationsRead(ids: [String]?) async throws {
        try await postVoid("/api/notifications/read", body: MarkNotificationsReadRequest(ids: ids))
    }

    // Security
    func securityOverview() async throws -> SecurityOverview {
        try await get("/api/security/overview")
    }
}

/// Encodes as JSON `null`-free empty object so endpoints with no body still
/// receive a valid application/json body (many Fastify routes accept {}).
private struct OptionalEmptyBody: Encodable {
    func encode(to encoder: Encoder) throws {
        _ = encoder.container(keyedBy: EmptyKey.self)
    }
    enum EmptyKey: String, CodingKey { case placeholder }
}

extension Error {
    var isAPIAuthFailure: Bool {
        (self as? APIError)?.isAuthFailure == true
    }
}
