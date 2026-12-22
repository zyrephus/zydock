import Foundation
import Network
import SQLite3

/// In-process HTTP/1.1 hook server listening on port 6767 using Network.framework.
/// Replaces the standalone Go daemon (`zydockd`) for receiving lifecycle hook events
/// from Claude Code, Codex CLI, Grok CLI, and Antigravity.
final class HookServer {
    static let shared = HookServer()

    private let port: NWEndpoint.Port = 6767
    private let queue = DispatchQueue(label: "com.wilson.zydock.hookserver")
    private let idleTTL: TimeInterval = 30 * 60
    private let activeTTL: TimeInterval = 2 * 60 * 60
    private let reaperInterval: TimeInterval = 60
    private let maxRequestBytes = 4 * 1024 * 1024
    private let antigravityConversations = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".gemini/antigravity-cli/conversations", isDirectory: true)

    private var listener: NWListener?
    private var reaperTimer: DispatchSourceTimer?
    private var antigravityTimer: DispatchSourceTimer?
    private var shouldRun = false

    private var sessions: [String: SessionRecord] = [:]
    private var claimedBy: [String: String] = [:] // raw session_id -> non-claude agent (prevents Grok compat dupes)

    private var _isListening = false
    private var _onUpdate: ((StateUpdate) -> Void)?
    private var _onListeningChange: ((Bool) -> Void)?

    var isListening: Bool {
        queue.sync { _isListening }
    }

    var onUpdate: ((StateUpdate) -> Void)? {
        get { queue.sync { _onUpdate } }
        set { queue.sync { _onUpdate = newValue } }
    }

    var onListeningChange: ((Bool) -> Void)? {
        get { queue.sync { _onListeningChange } }
        set { queue.sync { _onListeningChange = newValue } }
    }

    private init() {}

    // MARK: - Lifecycle

    func start() {
        queue.async { [weak self] in
            guard let self, !self.shouldRun else { return }
            self.shouldRun = true
            self.startListener()
            self.startReaper()
            self.startAntigravityMonitor()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.shouldRun = false
            self.reaperTimer?.cancel()
            self.reaperTimer = nil
            self.antigravityTimer?.cancel()
            self.antigravityTimer = nil
            self.listener?.stateUpdateHandler = nil
            self.listener?.newConnectionHandler = nil
            self.listener?.cancel()
            self.listener = nil
            self.setListening(false)
        }
    }

    /// Returns a snapshot of `StateUpdate` values for all currently active sessions.
    func snapshotUpdates() -> [StateUpdate] {
        queue.sync {
            sessions.values.map(\.stateUpdate)
        }
    }

    // MARK: - Listener

    private func startListener() {
        guard shouldRun, listener == nil else { return }

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true

        do {
            let newListener = try NWListener(using: params, on: port)
            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    NSLog("zydock: hook server listening on :\(self.port.rawValue)")
                    self.setListening(true)
                case .failed(let error):
                    NSLog("zydock: hook server failed: \(error)")
                    self.setListening(false)
                    self.listener?.cancel()
                    self.listener = nil
                    if self.shouldRun {
                        self.queue.asyncAfter(deadline: .now() + 2) { [weak self] in
                            self?.startListener()
                        }
                    }
                case .cancelled:
                    self.setListening(false)
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }

            self.listener = newListener
            newListener.start(queue: queue)
        } catch {
            NSLog("zydock: failed to create hook server listener: \(error)")
            setListening(false)
        }
    }

    private func setListening(_ listening: Bool) {
        guard _isListening != listening else { return }
        _isListening = listening
        let callback = _onListeningChange
        if let callback {
            DispatchQueue.main.async {
                callback(listening)
            }
        }
    }

    // MARK: - Stale Session Reaper

    private func startReaper() {
        reaperTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + reaperInterval, repeating: reaperInterval)
        timer.setEventHandler { [weak self] in
            self?.reapStale(now: Date())
        }
        reaperTimer = timer
        timer.resume()
    }

    private func reapStale(now: Date) {
        var expired: [StateUpdate] = []
        for (id, session) in sessions {
            let ttl = (session.state == .idle) ? idleTTL : activeTTL
            if now.timeIntervalSince(session.updatedAt) >= ttl {
                expired.append(StateUpdate(
                    sessionID: id,
                    agent: AgentKind(rawValue: session.agent) ?? .unknown,
                    state: .disconnected,
                    tool: nil,
                    cwd: session.cwd.isEmpty ? nil : session.cwd,
                    ts: Self.unixMillis(now)
                ))
                sessions.removeValue(forKey: id)
            }
        }

        for update in expired {
            emit(update)
        }
    }

    // MARK: - Antigravity CLI Approvals

    private func startAntigravityMonitor() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .seconds(1), leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            self?.refreshAntigravityApprovals()
        }
        antigravityTimer = timer
        timer.resume()
    }

    private func refreshAntigravityApprovals() {
        for (id, var session) in sessions where session.agent == "antigravity" && session.hookState != .idle {
            let rawID = id.dropFirst("antigravity:".count)
            guard let conversationID = UUID(uuidString: String(rawID)) else { continue }
            let database = antigravityConversations
                .appendingPathComponent(conversationID.uuidString.lowercased() + ".db")
            guard let waiting = Self.hasAntigravityApproval(in: database),
                  waiting != session.hasAntigravityApproval else { continue }

            let previousState = session.state
            session.hasAntigravityApproval = waiting
            if session.state != previousState {
                session.updatedAt = Date()
                emit(session.stateUpdate)
            }
            sessions[id] = session
        }
    }

    private static func hasAntigravityApproval(in url: URL) -> Bool? {
        var database: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(database) }
        guard result == SQLITE_OK else { return nil }

        // agy stores CORTEX_STEP_STATUS_WAITING (9) while the tool awaits a response.
        // A normal read-only connection sees updates in the write-ahead log.
        let sql = "SELECT EXISTS(SELECT 1 FROM steps WHERE status = 9)"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return sqlite3_column_int(statement, 0) != 0
    }

    // MARK: - HTTP/1.1 Connection Handling

    private func handleConnection(_ connection: NWConnection) {
        connection.stateUpdateHandler = { state in
            if case .failed = state {
                connection.cancel()
            }
        }
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data(), sentContinue: false)
    }

    private static let headerTerminator = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n

    private func receiveRequest(on connection: NWConnection, buffer: Data, sentContinue: Bool) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }

            if error != nil {
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }

            if accumulated.count > self.maxRequestBytes {
                self.sendResponse(on: connection, status: "413 Payload Too Large", contentType: "text/plain", body: Data("payload too large".utf8))
                return
            }

            var continueSent = sentContinue
            if let headerRange = accumulated.range(of: Self.headerTerminator) {
                let headerData = accumulated.subdata(in: accumulated.startIndex..<headerRange.lowerBound)
                guard let parsed = self.parseRequestHead(headerData) else {
                    self.sendResponse(on: connection, status: "400 Bad Request", contentType: "text/plain", body: Data("bad request".utf8))
                    return
                }

                let bodyStart = headerRange.upperBound
                let bodySlice = accumulated.subdata(in: bodyStart..<accumulated.endIndex)

                if !continueSent, parsed.expectContinue, parsed.contentLength > bodySlice.count {
                    continueSent = true
                    connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
                }

                if parsed.isChunked {
                    if let decoded = Self.decodeChunkedBody(bodySlice) {
                        self.routeRequest(method: parsed.method, path: parsed.path, body: decoded, on: connection)
                        return
                    } else if isComplete {
                        self.sendResponse(on: connection, status: "400 Bad Request", contentType: "text/plain", body: Data("invalid chunked body".utf8))
                        return
                    }
                } else if bodySlice.count >= parsed.contentLength {
                    let body = bodySlice.prefix(parsed.contentLength)
                    self.routeRequest(method: parsed.method, path: parsed.path, body: Data(body), on: connection)
                    return
                } else if isComplete {
                    self.routeRequest(method: parsed.method, path: parsed.path, body: bodySlice, on: connection)
                    return
                }
            } else if isComplete {
                connection.cancel()
                return
            }

            self.receiveRequest(on: connection, buffer: accumulated, sentContinue: continueSent)
        }
    }

    private struct ParsedHead {
        let method: String
        let path: String
        let contentLength: Int
        let isChunked: Bool
        let expectContinue: Bool
    }

    private func parseRequestHead(_ data: Data) -> ParsedHead? {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }

        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let path = rawTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? rawTarget

        var contentLength = 0
        var isChunked = false
        var expectContinue = false

        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch name {
            case "content-length":
                if let len = Int(value), len >= 0 {
                    contentLength = len
                }
            case "transfer-encoding":
                if value.lowercased().contains("chunked") {
                    isChunked = true
                }
            case "expect":
                if value.lowercased() == "100-continue" {
                    expectContinue = true
                }
            default:
                break
            }
        }

        return ParsedHead(
            method: method,
            path: path,
            contentLength: contentLength,
            isChunked: isChunked,
            expectContinue: expectContinue
        )
    }

    private static func decodeChunkedBody(_ data: Data) -> Data? {
        let crlf = Data([0x0D, 0x0A])
        var cursor = data.startIndex
        var result = Data()

        while cursor < data.endIndex {
            guard let lineEnd = data.range(of: crlf, in: cursor..<data.endIndex) else {
                return nil
            }
            let sizeLine = String(data: data[cursor..<lineEnd.lowerBound], encoding: .ascii) ?? ""
            let hexPart = sizeLine.split(separator: ";", maxSplits: 1).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let chunkSize = Int(hexPart, radix: 16), chunkSize >= 0 else {
                return nil
            }
            cursor = lineEnd.upperBound
            if chunkSize == 0 {
                // Need trailing CRLF (or trailers ending in CRLF)
                if data.range(of: crlf, in: cursor..<data.endIndex) != nil {
                    return result
                }
                return nil
            }
            guard cursor + chunkSize + 2 <= data.endIndex else {
                return nil
            }
            result.append(data[cursor..<(cursor + chunkSize)])
            cursor += chunkSize + 2
        }
        return nil
    }

    private func routeRequest(method: String, path: String, body: Data, on connection: NWConnection) {
        if path == "/health" {
            guard method == "GET" else {
                sendResponse(on: connection, status: "405 Method Not Allowed", contentType: "text/plain", body: Data("method not allowed".utf8))
                return
            }
            sendResponse(on: connection, status: "200 OK", contentType: "text/plain", body: Data("ok".utf8))
            return
        }

        if path == "/status" {
            guard method == "GET" else {
                sendResponse(on: connection, status: "405 Method Not Allowed", contentType: "text/plain", body: Data("method not allowed".utf8))
                return
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let payload = (try? encoder.encode(Array(sessions.values))) ?? Data("[]".utf8)
            sendResponse(on: connection, status: "200 OK", contentType: "application/json", body: payload)
            return
        }

        if path == "/events" || path.hasPrefix("/events/") {
            guard method == "POST" else {
                sendResponse(on: connection, status: "405 Method Not Allowed", contentType: "text/plain", body: Data("method not allowed".utf8))
                return
            }

            let raw: RawHookPayload
            do {
                raw = try JSONDecoder().decode(RawHookPayload.self, from: body)
            } catch {
                sendResponse(on: connection, status: "400 Bad Request", contentType: "text/plain", body: Data("invalid JSON".utf8))
                return
            }

            let routeAgent = Self.agentFromPath(path)
            let event = Self.normalizePayload(routeAgent: routeAgent, raw: raw)
            handleEvent(event)

            // Respond 200 immediately — hooks have short timeouts.
            sendEmptyOK(on: connection)
            return
        }

        sendResponse(on: connection, status: "404 Not Found", contentType: "text/plain", body: Data("not found".utf8))
    }

    private func sendEmptyOK(on connection: NWConnection) {
        let response = Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func sendResponse(on connection: NWConnection, status: String, contentType: String, body: Data) {
        var response = Data("HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Payload Normalization

    private static func agentFromPath(_ path: String) -> String {
        guard path.hasPrefix("/events") else { return "" }
        let suffix = String(path.dropFirst("/events".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !suffix.isEmpty else { return "" }
        let firstSegment = suffix.split(separator: "/", maxSplits: 1).first.map(String.init) ?? suffix
        return firstSegment.lowercased()
    }

    private static func normalizePayload(routeAgent: String, raw: RawHookPayload) -> NormalizedEvent {
        var agent = routeAgent

        // Infer or disambiguate agent when hitting /events or /events/claude.
        // Grok CLI has a Claude Code compatibility layer that can fire Claude's
        // hooks with camelCase fields (sessionId/hookEventName); routing those
        // to "grok" prevents duplicate ghost sessions under "claude".
        if agent.isEmpty || agent == "claude" {
            if let convID = raw.conversationID, !convID.isEmpty {
                agent = "antigravity"
            } else if (raw.sessionIDSnake ?? "").isEmpty && !(raw.sessionIDCamel ?? "").isEmpty {
                agent = "grok"
            } else {
                agent = "claude"
            }
        }

        let eventName = firstNonEmpty(raw.hookEventNameSnake, raw.hookEventNameCamel)
        let sessionID = firstNonEmpty(raw.sessionIDSnake, raw.sessionIDCamel, raw.conversationID)
        let toolName = firstNonEmpty(raw.toolNameSnake, raw.toolNameCamel, raw.toolCall?.name)
        let notificationType = firstNonEmpty(raw.notificationTypeSnake, raw.notificationTypeCamel)
        let cwd = firstNonEmpty(raw.cwd, raw.workspaceRoot, raw.workspacePaths?.first)

        return NormalizedEvent(
            agent: agent,
            eventName: eventName,
            sessionID: sessionID,
            toolName: toolName,
            notificationType: notificationType,
            cwd: cwd
        )
    }

    private static func firstNonEmpty(_ values: String?...) -> String {
        for value in values {
            if let value, !value.isEmpty {
                return value
            }
        }
        return ""
    }

    // MARK: - State Transitions

    private func handleEvent(_ event: NormalizedEvent) {
        let agent = event.agent.isEmpty ? "claude" : event.agent
        let rawID = event.sessionID.isEmpty ? "default" : event.sessionID

        // Deduplicate Grok's Claude Code compatibility layer: Grok also executes
        // hooks from ~/.claude/settings.json using the same raw session_id. Once
        // Grok claims a raw session ID, ignore duplicate claude events for it and
        // evict any claude ghost session that arrived milliseconds earlier.
        if rawID != "default" {
            if agent == "claude" {
                if claimedBy[rawID] == "grok" {
                    return
                }
            } else if agent == "grok" {
                claimedBy[rawID] = "grok"
                let ghostID = "claude:\(rawID)"
                if let ghost = sessions.removeValue(forKey: ghostID) {
                    emit(StateUpdate(
                        sessionID: ghostID,
                        agent: .claude,
                        state: .disconnected,
                        tool: nil,
                        cwd: ghost.cwd.isEmpty ? nil : ghost.cwd,
                        ts: Self.unixMillis(Date())
                    ))
                }
            }
        }

        // Namespace by agent so IDs from different tools never collide.
        let sessionID = "\(agent):\(rawID)"
        let agentKind = AgentKind(rawValue: agent) ?? .unknown

        if event.eventName == "SessionEnd" {
            if let session = sessions.removeValue(forKey: sessionID) {
                emit(StateUpdate(
                    sessionID: sessionID,
                    agent: agentKind,
                    state: .disconnected,
                    tool: nil,
                    cwd: session.cwd.isEmpty ? nil : session.cwd,
                    ts: Self.unixMillis(Date())
                ))
            }
            return
        }

        var session = sessions[sessionID] ?? SessionRecord(
            id: sessionID,
            agent: agent,
            hookState: .disconnected,
            toolName: "",
            cwd: "",
            updatedAt: Date()
        )

        if !event.cwd.isEmpty {
            session.cwd = event.cwd
        }

        let newState: DockState
        var toolName = ""

        switch event.eventName {
        case "SessionStart":
            newState = .idle
        case "UserPromptSubmit", "PreInvocation":
            newState = .thinking
        case "PreToolUse":
            newState = .toolActive
            toolName = event.toolName
        case "PostToolUse", "PostToolUseFailure", "PostInvocation", "PermissionDenied":
            newState = .thinking
        case "PermissionRequest":
            newState = .waitingPermission
        case "Notification":
            if event.notificationType == "permission_prompt" {
                newState = .waitingPermission
            } else {
                if sessions[sessionID] != nil {
                    sessions[sessionID] = session
                }
                return
            }
        case "Stop", "StopFailure", "Interrupt":
            newState = .idle
        default:
            if sessions[sessionID] != nil {
                sessions[sessionID] = session
            }
            return
        }

        let now = Date()
        let previousState = session.state
        let previousTool = session.toolName
        session.updatedAt = now
        session.hookState = newState
        if newState == .idle {
            session.hasAntigravityApproval = false
        }
        session.toolName = toolName
        sessions[sessionID] = session

        if session.state != previousState || toolName != previousTool {
            emit(session.stateUpdate)
        }
    }

    private func emit(_ update: StateUpdate) {
        let callback = _onUpdate
        if let callback {
            DispatchQueue.main.async {
                callback(update)
            }
        }
    }

    fileprivate static func unixMillis(_ date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970 * 1000)
    }
}

// MARK: - Internal Models

private struct RawHookPayload: Decodable {
    struct ToolCall: Decodable {
        let name: String?
    }

    // snake_case (Claude Code, Codex CLI)
    let hookEventNameSnake: String?
    let sessionIDSnake: String?
    let toolNameSnake: String?
    let notificationTypeSnake: String?

    // camelCase (Grok CLI, Antigravity)
    let hookEventNameCamel: String?
    let sessionIDCamel: String?
    let conversationID: String?
    let toolNameCamel: String?
    let notificationTypeCamel: String?
    let workspaceRoot: String?
    let workspacePaths: [String]?

    // Antigravity nested toolCall object
    let toolCall: ToolCall?

    // Shared
    let cwd: String?

    enum CodingKeys: String, CodingKey {
        case hookEventNameSnake = "hook_event_name"
        case sessionIDSnake = "session_id"
        case toolNameSnake = "tool_name"
        case notificationTypeSnake = "notification_type"
        case hookEventNameCamel = "hookEventName"
        case sessionIDCamel = "sessionId"
        case conversationID = "conversationId"
        case toolNameCamel = "toolName"
        case notificationTypeCamel = "notificationType"
        case workspaceRoot = "workspaceRoot"
        case workspacePaths = "workspacePaths"
        case toolCall = "toolCall"
        case cwd = "cwd"
    }
}

private struct NormalizedEvent {
    let agent: String
    let eventName: String
    let sessionID: String
    let toolName: String
    let notificationType: String
    let cwd: String
}

private struct SessionRecord: Encodable {
    let id: String
    let agent: String
    var hookState: DockState
    var hasAntigravityApproval = false
    var toolName: String
    var cwd: String
    var updatedAt: Date

    var state: DockState {
        hasAntigravityApproval ? .waitingPermission : hookState
    }

    var stateUpdate: StateUpdate {
        StateUpdate(
            sessionID: id,
            agent: AgentKind(rawValue: agent) ?? .unknown,
            state: state,
            tool: toolName.isEmpty ? nil : toolName,
            cwd: cwd.isEmpty ? nil : cwd,
            ts: HookServer.unixMillis(updatedAt)
        )
    }

    enum CodingKeys: String, CodingKey {
        case id = "session_id"
        case agent
        case state
        case toolName = "tool"
        case cwd
        case updatedAt = "updated_at"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        if !agent.isEmpty { try container.encode(agent, forKey: .agent) }
        try container.encode(state, forKey: .state)
        if !toolName.isEmpty { try container.encode(toolName, forKey: .toolName) }
        if !cwd.isEmpty { try container.encode(cwd, forKey: .cwd) }
        try container.encode(updatedAt, forKey: .updatedAt)
    }
}
