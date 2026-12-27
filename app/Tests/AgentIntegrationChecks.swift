import Foundation
import Network
import SQLite3

private struct CheckFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw CheckFailure(message: message) }
}

@main
struct AgentIntegrationChecks {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        try await MainActor.run { try checkConfiguration(in: directory.appendingPathComponent("home")) }
        try await checkTracking(in: directory.appendingPathComponent("conversations"))
        print("Agent setup, cleanup, hook delivery, and Antigravity approval checks passed.")
    }

    @MainActor
    private static func checkConfiguration(in home: URL) throws {
        let suite = "zydock-test-\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw CheckFailure(message: "Could not open fixture defaults")
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let installer = HookInstaller(home: home)
        let claude = home.appendingPathComponent(".claude/settings.json")
        let codex = home.appendingPathComponent(".codex/config.toml")
        let grok = home.appendingPathComponent(".grok/hooks/zydock.json")
        let agy = home.appendingPathComponent(".gemini/config/hooks.json")
        let sentinel = #"{"model":"keep this"}"#
        try fixture(sentinel, at: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: claude.path)
        try fixture("model = \"keep this\"\n", at: codex)
        try fixture("{}", at: grok)
        let agyConfig = #"{"other-plugin":{"Stop":[{"type":"command","command":"echo keep"}]}}"#
        try fixture(agyConfig, at: agy)
        let initial = try [claude, codex, grok, agy].map { try Data(contentsOf: $0) }

        let integrations = AgentIntegrations(installer: installer, defaults: defaults, updateTracking: { _ in })
        integrations.prepareForLaunch()
        integrations.connect([])
        try check(try [claude, codex, grok, agy].map { try Data(contentsOf: $0) } == initial,
                  "First launch and Skip must leave configs byte-for-byte unchanged")

        integrations.connect([.claude])
        try check(try installer.isConfigured(.claude), "Claude hooks were not installed")
        let mode = try FileManager.default.attributesOfItem(atPath: claude.path)[.posixPermissions] as? Int
        try check(mode == 0o600, "Atomic replacement changed config file permissions")
        for agent in [CodingAgent.codex, .grok, .antigravity] {
            try check(try !installer.containsHooks(for: agent), "An unselected agent received hooks")
        }

        integrations.connect(Set(CodingAgent.allCases))
        for agent in CodingAgent.allCases {
            try check(try installer.isConfigured(agent), "\(agent) was not configured")
        }
        let configuredCodex = try Data(contentsOf: codex)
        let configuredClaude = try Data(contentsOf: claude)
        integrations.connect([.claude])
        try check(try Data(contentsOf: claude) == configuredClaude, "Repair rewrote an unchanged config")

        // Older installers used this unqualified endpoint. It can share a matcher
        // group with a handler belonging to someone else.
        try fixture(#"{"hooks":{"Stop":[{"matcher":"*","hooks":[{"type":"http","url":"http://localhost:6767/events"},{"type":"command","command":"echo keep"}]}]},"model":"keep this"}"#, at: claude)
        try fixture("invalid JSON", at: grok)

        let upgradeSuite = suite + "-upgrade"
        guard let previousDefaults = UserDefaults(suiteName: upgradeSuite) else {
            throw CheckFailure(message: "Could not open migration defaults")
        }
        defer { previousDefaults.removePersistentDomain(forName: upgradeSuite) }
        previousDefaults.set(true, forKey: OnboardingState.completedKey)
        var authorized: Set<CodingAgent> = Set(CodingAgent.allCases)
        let updater = AgentIntegrations(installer: installer, defaults: previousDefaults) { authorized = $0 }
        updater.prepareForLaunch()
        try check(authorized.isEmpty, "Migration retained an automatically installed connection")
        try check(updater.consumeUpgradeNotice() && !updater.consumeUpgradeNotice(), "Migration notice must be one-time")
        try check(updater.statuses.first { $0.agent == .grok }?.status == .cleanupNeeded, "Malformed config needs retry")
        try check(try String(contentsOf: grok, encoding: .utf8) == "invalid JSON", "Migration overwrote invalid config")
        try check(try Data(contentsOf: codex) == configuredCodex, "Cleanup changed Codex's shared hook setting")
        let remaining = try String(contentsOf: claude, encoding: .utf8)
        try check(remaining.contains("echo keep") && remaining.contains("keep this") && !remaining.contains("6767"),
                  "Migration must preserve mixed hook groups and unrelated settings")
        try check(try String(contentsOf: agy, encoding: .utf8).contains("other-plugin") &&
                  !installer.containsHooks(for: .antigravity), "Cleanup changed Antigravity's unrelated plugin")

        try fixture("{}", at: grok)
        updater.disconnect(.grok)
        updater.connect([.grok])
        try check(authorized == [.grok], "Successful cleanup did not allow reconnect")
        let reopened = AgentIntegrations(installer: installer, defaults: previousDefaults) { authorized = $0 }
        reopened.prepareForLaunch()
        try check(authorized == [.grok], "Relaunch did not restore the explicit choice")
        reopened.disconnectAll()
        reopened.prepareForLaunch()
        try check(authorized.isEmpty && !installer.containsHooks(for: .grok), "Bulk removal was not persistent")

        try fixture("[features]\nhooks = false\n", at: codex)
        reopened.connect([.codex])
        try check(authorized.isEmpty && !installer.containsHooks(for: .codex), "Connect overrode Codex's disabled flag")
    }

    private static func checkTracking(in conversations: URL) async throws {
        let server = HookServer(port: .any, conversations: conversations)
        server.setAllowedAgents([.claude, .antigravity])
        server.start()
        defer { server.stop() }
        try await waitFor("hook listener") { server.listeningPort != nil }
        guard let port = server.listeningPort else { throw CheckFailure(message: "No bound port") }

        let conversation = UUID().uuidString.lowercased()
        let path = conversations.appendingPathComponent(conversation + ".db")
        let agyEvent = "{\"hookEventName\":\"PreInvocation\",\"conversationId\":\"\(conversation)\"}"
        let claudeEvent = #"{"hook_event_name":"UserPromptSubmit","session_id":"claude-fixture"}"#
        let codexEvent = #"{"hook_event_name":"UserPromptSubmit","session_id":"codex-fixture"}"#

        try await post("invalid payload", agent: "antigravity", port: port)
        try check(server.snapshotUpdates().isEmpty, "Disabled server retained an event")
        server.setTrackingEnabled(true)
        try await post(codexEvent, agent: "codex", port: port)
        try check(server.snapshotUpdates().isEmpty, "An unapproved agent was tracked")
        try await post(claudeEvent, agent: "claude", port: port)
        try await post(agyEvent, agent: "antigravity", port: port)
        try check(server.snapshotUpdates().count == 2, "Expected one independently tracked session per agent")

        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
        let writer = try DatabaseWriter(path)
        try writer.execute("PRAGMA journal_mode=WAL; CREATE TABLE steps(status INTEGER); INSERT INTO steps VALUES (9);")
        try await waitFor("pending approval after database/WAL creation") {
            server.snapshotUpdates().contains { $0.agent == .antigravity && $0.state == .waitingPermission }
        }
        try writer.execute("UPDATE steps SET status = 1;")
        try await waitFor("approval cleared by a WAL write") {
            server.snapshotUpdates().contains { $0.agent == .antigravity && $0.state == .thinking }
        }
        writer.close()
        let replacement = try DatabaseWriter(path)
        try replacement.execute("PRAGMA journal_mode=WAL; UPDATE steps SET status = 9;")
        try await waitFor("approval after WAL recreation") {
            server.snapshotUpdates().contains { $0.agent == .antigravity && $0.state == .waitingPermission }
        }

        try replacement.execute("UPDATE steps SET status = 1;")
        try await waitFor("approval cleared before replacing the database") {
            server.snapshotUpdates().contains { $0.agent == .antigravity && $0.state == .thinking }
        }
        replacement.close()
        try FileManager.default.moveItem(at: path, to: path.appendingPathExtension("retired"))
        let recreated = try DatabaseWriter(path)
        try recreated.execute("CREATE TABLE steps(status INTEGER); INSERT INTO steps VALUES (9);")
        try await waitFor("approval after database replacement") {
            server.snapshotUpdates().contains { $0.agent == .antigravity && $0.state == .waitingPermission }
        }

        let stop = "{\"hookEventName\":\"Stop\",\"conversationId\":\"\(conversation)\"}"
        try await post(stop, agent: "antigravity", port: port)
        try recreated.execute("UPDATE steps SET status = 1;")
        try await Task.sleep(for: .milliseconds(200))
        try check(server.snapshotUpdates().contains { $0.agent == .antigravity && $0.state == .idle },
                  "A database write changed a finished session")

        server.setTrackingEnabled(false)
        try await post(agyEvent, agent: "antigravity", port: port)
        try check(server.snapshotUpdates().isEmpty, "Turning Agents off did not clear tracked sessions")
        server.setTrackingEnabled(true)
        try check(server.snapshotUpdates().isEmpty, "Re-enabling restored a stale session")
        try await post(agyEvent, agent: "antigravity", port: port)
        server.setAllowedAgents([.claude])
        try await post(agyEvent, agent: "antigravity", port: port)
        try check(server.snapshotUpdates().isEmpty, "Disconnect did not suppress cached hooks")
        try await post(claudeEvent, agent: "claude", port: port)
        try check(server.snapshotUpdates().count == 1, "Disconnect interfered with another agent")
    }

    private static func fixture(_ contents: String, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func post(_ body: String, agent: String, port: UInt16) async throws {
        guard let url = URL(string: "http://127.0.0.1:\(port)/events/\(agent)") else {
            throw CheckFailure(message: "Invalid test URL")
        }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        let (_, response) = try await URLSession.shared.data(for: request)
        try check((response as? HTTPURLResponse)?.statusCode == 200, "Expected hook acknowledgement")
    }

    private static func waitFor(_ description: String, condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CheckFailure(message: "Timed out waiting for \(description)") }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}

private final class DatabaseWriter {
    private var handle: OpaquePointer?

    init(_ url: URL) throws {
        guard sqlite3_open(url.path, &handle) == SQLITE_OK else {
            close()
            throw CheckFailure(message: "Could not open SQLite fixture")
        }
    }

    deinit { close() }

    func close() {
        if let handle { sqlite3_close(handle) }
        handle = nil
    }

    func execute(_ sql: String) throws {
        try check(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK, "Could not update SQLite fixture")
    }
}
