import Foundation
import Network
import XCTest

final class HookServerRegressionTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zydock-hook-regression-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        tempDirectory = nil
        try super.tearDownWithError()
    }

    /// Reproduces `TestMultiAgentNormalizationAndConcurrency` from the retired Go daemon tests:
    /// all four agents running concurrently, shared raw IDs without collision, Grok camelCase
    /// compat routing + deduplication, and Antigravity PreInvocation -> Stop transitions.
    @MainActor
    func testMultiAgentNormalizationConcurrencyAndGrokCamelCompat() async throws {
        let server = HookServer(port: .any, conversations: tempDirectory.appendingPathComponent("conversations"))
        var updates: [StateUpdate] = []
        server.onUpdate = { update in
            updates.append(update)
        }
        server.setAllowedAgents(Set(CodingAgent.allCases))
        server.setTrackingEnabled(true)
        server.start()
        defer { server.stop() }

        try await AgentIntegrationChecks.waitFor("hook listener") { server.listeningPort != nil }
        let port = try XCTUnwrap(server.listeningPort)

        try await AgentIntegrationChecks.post(
            #"{"hook_event_name":"UserPromptSubmit","session_id":"s1","cwd":"/work/claude-proj"}"#,
            agent: "claude",
            port: port
        )
        try await AgentIntegrationChecks.post(
            #"{"hook_event_name":"PermissionRequest","session_id":"s1","cwd":"/work/codex-proj"}"#,
            agent: "codex",
            port: port
        )
        try await AgentIntegrationChecks.post(
            #"{"hookEventName":"PreToolUse","sessionId":"grok-s1","toolName":"Bash","workspaceRoot":"/work/grok-proj"}"#,
            agent: "grok",
            port: port
        )
        try await AgentIntegrationChecks.post(
            #"{"hookEventName":"PreToolUse","conversationId":"s1","toolCall":{"name":"run_command"},"workspacePaths":["/work/agy-proj"]}"#,
            agent: "antigravity",
            port: port
        )

        let sessions = server.snapshotUpdates()
        XCTAssertEqual(sessions.count, 4, "Expected 4 concurrent sessions without raw ID collisions")

        let byID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.sessionID, $0) })

        let claude = try XCTUnwrap(byID["claude:s1"])
        XCTAssertEqual(claude.agent, .claude)
        XCTAssertEqual(claude.state, .thinking)
        XCTAssertEqual(claude.cwd, "/work/claude-proj")

        let codex = try XCTUnwrap(byID["codex:s1"])
        XCTAssertEqual(codex.agent, .codex)
        XCTAssertEqual(codex.state, .waitingPermission)
        XCTAssertEqual(codex.cwd, "/work/codex-proj")

        let grok = try XCTUnwrap(byID["grok:grok-s1"])
        XCTAssertEqual(grok.agent, .grok)
        XCTAssertEqual(grok.state, .toolActive)
        XCTAssertEqual(grok.tool, "Bash")
        XCTAssertEqual(grok.cwd, "/work/grok-proj")

        let agy = try XCTUnwrap(byID["antigravity:s1"])
        XCTAssertEqual(agy.agent, .antigravity)
        XCTAssertEqual(agy.state, .toolActive)
        XCTAssertEqual(agy.tool, "run_command")
        XCTAssertEqual(agy.cwd, "/work/agy-proj")

        await drainMainQueue()
        let updatesBeforeCompat = updates.count
        XCTAssertEqual(updatesBeforeCompat, 4)

        // Grok compat layer hitting /events/claude with camelCase sessionId must route
        // to grok:grok-s1, avoid creating a ghost claude session, and deduplicate unchanged state.
        try await AgentIntegrationChecks.post(
            #"{"hookEventName":"PreToolUse","sessionId":"grok-s1","toolName":"Bash"}"#,
            agent: "claude",
            port: port
        )
        await drainMainQueue()
        XCTAssertEqual(server.snapshotUpdates().count, 4)
        XCTAssertNil(server.snapshotUpdates().first { $0.sessionID == "claude:grok-s1" })
        XCTAssertEqual(updates.count, updatesBeforeCompat, "Duplicate Grok compat event should not emit an extra update")

        // Antigravity PreInvocation -> Stop transition.
        try await AgentIntegrationChecks.post(
            #"{"hookEventName":"PreInvocation","conversationId":"s1"}"#,
            agent: "antigravity",
            port: port
        )
        XCTAssertEqual(server.snapshotUpdates().first { $0.sessionID == "antigravity:s1" }?.state, .thinking)

        try await AgentIntegrationChecks.post(
            #"{"hookEventName":"Stop","conversationId":"s1"}"#,
            agent: "antigravity",
            port: port
        )
        XCTAssertEqual(server.snapshotUpdates().first { $0.sessionID == "antigravity:s1" }?.state, .idle)
    }

    /// Reproduces `TestGrokSnakeCaseCompatDeduplication` from the retired Go daemon tests:
    /// Grok firing Claude's hook first with snake_case UUID, then Grok's own hook evicting
    /// the ghost Claude session and suppressing subsequent Claude-compat events for that UUID.
    @MainActor
    func testGrokSnakeCaseCompatDeduplication() async throws {
        let server = HookServer(port: .any, conversations: tempDirectory.appendingPathComponent("conversations"))
        var updates: [StateUpdate] = []
        server.onUpdate = { update in
            updates.append(update)
        }
        server.setAllowedAgents(Set(CodingAgent.allCases))
        server.setTrackingEnabled(true)
        server.start()
        defer { server.stop() }

        try await AgentIntegrationChecks.waitFor("hook listener") { server.listeningPort != nil }
        let port = try XCTUnwrap(server.listeningPort)

        let uuid = "774cc758-8fae-42b3-b55a-4b6ef27066bd"
        try await AgentIntegrationChecks.post(
            #"{"hook_event_name":"SessionStart","session_id":"\#(uuid)","cwd":"/work/zydock"}"#,
            agent: "claude",
            port: port
        )
        try await AgentIntegrationChecks.post(
            #"{"hook_event_name":"SessionStart","session_id":"\#(uuid)","cwd":"/work/zydock"}"#,
            agent: "grok",
            port: port
        )
        // Subsequent Claude-compat event for the same UUID must be ignored.
        try await AgentIntegrationChecks.post(
            #"{"hook_event_name":"UserPromptSubmit","session_id":"\#(uuid)"}"#,
            agent: "claude",
            port: port
        )

        let sessions = server.snapshotUpdates()
        XCTAssertEqual(sessions.count, 1)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.sessionID, "grok:\(uuid)")
        XCTAssertEqual(session.agent, .grok)
        XCTAssertEqual(session.state, .idle)
        XCTAssertEqual(session.cwd, "/work/zydock")

        await drainMainQueue()
        XCTAssertTrue(
            updates.contains { $0.sessionID == "claude:\(uuid)" && $0.state == .disconnected },
            "Evicted Claude ghost session should emit disconnected"
        )
    }

    /// Reproduces and extends `TestStaleSessionReaper` using a controlled clock:
    /// verifies both stale idle expiry (30m TTL) and stale active expiry (2h TTL).
    @MainActor
    func testStaleIdleAndActiveExpiryWithControlledTime() async throws {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = ControlledClock(baseDate)

        let server = HookServer(
            port: .any,
            conversations: tempDirectory.appendingPathComponent("conversations"),
            now: { clock.now }
        )
        var disconnected: [StateUpdate] = []
        server.onUpdate = { update in
            if update.state == .disconnected {
                disconnected.append(update)
            }
        }
        server.setAllowedAgents(Set(CodingAgent.allCases))
        server.setTrackingEnabled(true)
        server.start()
        defer { server.stop() }

        try await AgentIntegrationChecks.waitFor("hook listener") { server.listeningPort != nil }
        let port = try XCTUnwrap(server.listeningPort)

        // Idle Antigravity session + active Codex session created at baseDate.
        try await AgentIntegrationChecks.post(
            #"{"hookEventName":"Stop","conversationId":"conv-1","workspacePaths":["/work/app"]}"#,
            agent: "antigravity",
            port: port
        )
        try await AgentIntegrationChecks.post(
            #"{"hook_event_name":"PreToolUse","session_id":"codex-1","tool_name":"Bash"}"#,
            agent: "codex",
            port: port
        )
        XCTAssertEqual(server.snapshotUpdates().count, 2)

        // Just before idle TTL (30m): both sessions survive.
        clock.advance(by: 29 * 60 + 59)
        server.reapStaleSessions()
        await drainMainQueue()
        XCTAssertTrue(disconnected.isEmpty)
        XCTAssertEqual(server.snapshotUpdates().count, 2)

        // Past idle TTL (35m): idle Antigravity session is reaped; active Codex session remains.
        clock.set(baseDate.addingTimeInterval(35 * 60))
        server.reapStaleSessions()
        await drainMainQueue()
        XCTAssertEqual(disconnected.map(\.sessionID), ["antigravity:conv-1"])
        XCTAssertEqual(disconnected.first?.ts, Int64(baseDate.addingTimeInterval(35 * 60).timeIntervalSince1970 * 1000))
        XCTAssertEqual(server.snapshotUpdates().map(\.sessionID), ["codex:codex-1"])

        // Just before active TTL (2h): active Codex session still survives.
        clock.set(baseDate.addingTimeInterval(2 * 60 * 60 - 1))
        server.reapStaleSessions()
        await drainMainQueue()
        XCTAssertEqual(server.snapshotUpdates().map(\.sessionID), ["codex:codex-1"])

        // Past active TTL (2h05m): active Codex session is reaped.
        let activeExpiry = baseDate.addingTimeInterval(2 * 60 * 60 + 5 * 60)
        clock.set(activeExpiry)
        server.reapStaleSessions()
        await drainMainQueue()
        XCTAssertEqual(disconnected.map(\.sessionID), ["antigravity:conv-1", "codex:codex-1"])
        XCTAssertEqual(disconnected.last?.ts, Int64(activeExpiry.timeIntervalSince1970 * 1000))
        XCTAssertTrue(server.snapshotUpdates().isEmpty)
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

private final class ControlledClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) {
        self.current = initial
    }

    var now: Date {
        lock.withLock { current }
    }

    func set(_ date: Date) {
        lock.withLock { current = date }
    }

    func advance(by interval: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(interval) }
    }
}
