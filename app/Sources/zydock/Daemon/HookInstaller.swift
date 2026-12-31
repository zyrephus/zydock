import Foundation

/// Supported coding agents whose lifecycle hooks zydock can manage.
enum CodingAgent: String, CaseIterable, Identifiable {
    case claude
    case codex
    case grok
    case antigravity

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .grok: return "Grok CLI"
        case .antigravity: return "Antigravity"
        }
    }

    var assetName: String {
        switch self {
        case .claude: return "agent-claude"
        case .codex: return "agent-codex"
        case .grok: return "agent-grok"
        case .antigravity: return "agent-antigravity"
        }
    }

    var configPathDisplay: String {
        switch self {
        case .claude: return "~/.claude/settings.json"
        case .codex: return "~/.codex/hooks.json"
        case .grok: return "~/.grok/hooks/zydock.json"
        case .antigravity: return "~/.gemini/config/hooks.json"
        }
    }
}

enum AgentHookStatus: Equatable {
    case notDetected
    case detectedNotHooked
    case connected
    case unapproved
    case needsRepair
    case cleanupNeeded
    case unavailable

    var label: String {
        switch self {
        case .notDetected: return "Not Found"
        case .detectedNotHooked: return "Detected"
        case .connected: return "Hooks installed"
        case .unapproved: return "Approval needed"
        case .needsRepair: return "Repair needed"
        case .cleanupNeeded: return "Cleanup needed"
        case .unavailable: return "Config unavailable"
        }
    }
}

struct AgentHookInfo: Identifiable, Equatable {
    let agent: CodingAgent
    let status: AgentHookStatus
    var error: String? = nil
    var id: CodingAgent { agent }
}

/// Reads or edits only the files used by zydock's agent hooks.
struct HookInstaller {
    private typealias JSON = [String: Any]
    private static let endpoint = "http://localhost:6767/events"
    private let home: URL
    private let files = FileManager.default
    private let writeAtomically: (Data, URL) throws -> Void

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        writeAtomically: @escaping (Data, URL) throws -> Void = { data, url in
            try data.write(to: url, options: .atomic)
        }
    ) {
        self.home = home
        self.writeAtomically = writeAtomically
    }

    enum ConfigError: LocalizedError {
        case notDetected, invalidConfig, changed, codexHooksDisabled

        var errorDescription: String? {
            switch self {
            case .notDetected: return "This agent’s configuration was not found."
            case .invalidConfig: return "The configuration could not be read safely."
            case .changed: return "The configuration changed during setup. Try again."
            case .codexHooksDisabled: return "Enable hooks in Codex’s config.toml, then try again."
            }
        }
    }

    func isDetected(_ agent: CodingAgent) -> Bool {
        if agent == .claude { return files.fileExists(atPath: configURL(agent).path) }
        let directory = agent == .antigravity ? ".gemini" : ".\(agent.rawValue)"
        var isDirectory: ObjCBool = false
        return files.fileExists(atPath: home.appendingPathComponent(directory).path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    func containsHooks(for agent: CodingAgent) throws -> Bool {
        let (_, root) = try readJSON(at: configURL(agent))
        return try !NSDictionary(dictionary: root).isEqual(to: removingHooks(for: agent, from: root))
    }

    func isConfigured(_ agent: CodingAgent) throws -> Bool {
        let (_, root) = try readJSON(at: configURL(agent))
        if agent == .codex, try codexConfigUpdate().replacement != nil { return false }
        return try NSDictionary(dictionary: root).isEqual(to: installingHooks(for: agent, in: root))
    }

    func install(for agent: CodingAgent) throws {
        guard isDetected(agent) else { throw ConfigError.notDetected }
        let url = configURL(agent)
        let (original, root) = try readJSON(at: url)
        let updated = try installingHooks(for: agent, in: root)
        let featureUpdate = agent == .codex ? try codexConfigUpdate() : (nil, nil)
        let written = try writeJSON(updated, at: url, original: original, root: root)
        if let replacement = featureUpdate.1 {
            do {
                try replace(replacement, at: codexConfigURL, original: featureUpdate.0)
            } catch {
                if let written, (try? readData(at: url)) == written {
                    if let original {
                        try? replace(original, at: url, original: written)
                    } else {
                        try? files.removeItem(at: url)
                    }
                }
                throw error
            }
        }
    }

    /// Returns whether there were any hooks to remove. An empty config remains valid JSON.
    @discardableResult
    func remove(for agent: CodingAgent) throws -> Bool {
        let url = configURL(agent)
        let (original, root) = try readJSON(at: url)
        let updated = try removingHooks(for: agent, from: root)
        guard !NSDictionary(dictionary: root).isEqual(to: updated) else { return false }
        _ = try writeJSON(updated, at: url, original: original, root: root)
        return true
    }

    private func configURL(_ agent: CodingAgent) -> URL {
        home.appendingPathComponent(String(agent.configPathDisplay.dropFirst(2))).resolvingSymlinksInPath()
    }

    private var codexConfigURL: URL {
        home.appendingPathComponent(".codex/config.toml").resolvingSymlinksInPath()
    }

    private func readData(at url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func readJSON(at url: URL) throws -> (Data?, JSON) {
        guard let original = try readData(at: url) else { return (nil, [:]) }
        guard let root = try JSONSerialization.jsonObject(with: original) as? JSON else {
            throw ConfigError.invalidConfig
        }
        return (original, root)
    }

    private func writeJSON(_ updated: JSON, at url: URL, original: Data?, root: JSON) throws -> Data? {
        guard !NSDictionary(dictionary: root).isEqual(to: updated) else { return nil }
        var data = try JSONSerialization.data(withJSONObject: updated, options: [.prettyPrinted, .sortedKeys])
        data.append(0x0A)
        try replace(data, at: url, original: original)
        return data
    }

    private func replace(_ data: Data, at url: URL, original: Data?) throws {
        guard try readData(at: url) == original else { throw ConfigError.changed }
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeAtomically(data, url)
    }

    private func installingHooks(for agent: CodingAgent, in root: JSON) throws -> JSON {
        var updated = try removingHooks(for: agent, from: root)
        let handler = Self.handler(for: agent)
        if agent == .antigravity {
            var group = (updated["zydock"] as? JSON) ?? [:]
            group.removeValue(forKey: "enabled")
            for event in ["SessionStart", "PreInvocation", "PostInvocation", "Stop"] {
                group[event] = ((group[event] as? [JSON]) ?? []) + [handler]
            }
            group["PostToolUse"] = ((group["PostToolUse"] as? [JSON]) ?? [])
                + [["matcher": "*", "hooks": [handler]]]
            updated["zydock"] = group
        } else {
            var hooks = (updated["hooks"] as? JSON) ?? [:]
            let events: [String]
            switch agent {
            case .claude, .grok:
                let base = ["SessionStart", "SessionEnd", "UserPromptSubmit", "PreToolUse",
                            "PostToolUse", "PostToolUseFailure", "PermissionDenied", "Stop"]
                events = agent == .grok ? base + ["StopFailure"] : base
                hooks["Notification"] = ((hooks["Notification"] as? [JSON]) ?? [])
                    + [["matcher": "permission_prompt", "hooks": [handler]]]
            case .codex:
                events = ["SessionStart", "SessionEnd", "UserPromptSubmit", "PreToolUse",
                          "PostToolUse", "PermissionRequest", "Stop"]
            case .antigravity:
                events = []
            }
            for event in events {
                hooks[event] = ((hooks[event] as? [JSON]) ?? []) + [["hooks": [handler]]]
            }
            updated["hooks"] = hooks
        }
        return updated
    }

    private func removingHooks(for agent: CodingAgent, from root: JSON) throws -> JSON {
        var result = root
        let key = agent == .antigravity ? "zydock" : "hooks"
        guard let value = root[key] else { return root }
        guard let originalGroup = value as? JSON else { throw ConfigError.invalidConfig }
        var group = originalGroup

        for (event, value) in originalGroup where event != "enabled" {
            guard let entries = value as? [JSON] else { throw ConfigError.invalidConfig }
            var retained: [JSON] = []
            for var entry in entries {
                if let value = entry["hooks"] {
                    guard let handlers = value as? [JSON] else { throw ConfigError.invalidConfig }
                    let keep = handlers.filter { !Self.owns($0, for: agent) }
                    if keep.count == handlers.count {
                        retained.append(entry)
                    } else if !keep.isEmpty {
                        entry["hooks"] = keep
                        retained.append(entry)
                    }
                } else if !Self.owns(entry, for: agent) {
                    retained.append(entry)
                }
            }
            guard !NSArray(array: retained).isEqual(to: entries) else { continue }
            group[event] = retained.isEmpty ? nil : retained
        }
        guard !NSDictionary(dictionary: group).isEqual(to: originalGroup) else { return root }
        let isEmpty = group.isEmpty || (agent == .antigravity && Set(group.keys) == ["enabled"])
        result[key] = isEmpty ? nil : group
        return result
    }

    private static func handler(for agent: CodingAgent) -> JSON {
        if agent == .claude || agent == .grok {
            return ["type": "http", "url": endpoint + "/\(agent.rawValue)", "timeout": 5]
        }
        return ["type": "command", "command": curlCommand(for: agent), "timeout": 5]
    }

    private static func owns(_ handler: JSON, for agent: CodingAgent) -> Bool {
        if let url = handler["url"] as? String {
            return [endpoint, "http://127.0.0.1:6767/events"].contains {
                url == $0 || url == $0 + "/\(agent.rawValue)"
            }
        }
        guard let command = handler["command"] as? String else { return false }
        if command == curlCommand(for: agent) { return true }

        // Older bundles used a quoted path to zydockd followed by its emit subcommand.
        let pattern = #"^(?:'[^'\n]*/zydockd'|"[^"\n]*/zydockd"|[^\s'"]*/zydockd|zydockd) emit "#
            + agent.rawValue + "$"
        return command.range(of: pattern, options: .regularExpression) != nil
    }

    private static func curlCommand(for agent: CodingAgent) -> String {
        "/bin/sh -c 'curl -sS --max-time 0.2 -X POST -H \"Content-Type: application/json\" --data-binary @- http://127.0.0.1:6767/events/\(agent.rawValue) >/dev/null 2>&1; printf \"{}\\n\"'"
    }

    // Codex's shared feature flag also controls hooks belonging to other integrations.
    private func codexConfigUpdate() throws -> (original: Data?, replacement: Data?) {
        let original = try readData(at: codexConfigURL)
        let data = original ?? Data()
        guard let text = String(data: data, encoding: .utf8) else { throw ConfigError.invalidConfig }
        var lines = text.components(separatedBy: "\n")
        var featuresHeader: Int?
        var inFeatures = false
        var atRoot = true
        for (index, line) in lines.enumerated() {
            let content = line.prefix { $0 != "#" }.trimmingCharacters(in: .whitespacesAndNewlines)
            if content.hasPrefix("[") {
                atRoot = false
                inFeatures = ["[features]", #"["features"]"#, "['features']"].contains(content)
                if inFeatures { featuresHeader = index }
            } else {
                let assignment = content.split(separator: "=", maxSplits: 1).map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
                guard let key = assignment.first else { continue }
                if atRoot && key.hasPrefix("features.") && key != "features.hooks" {
                    throw ConfigError.invalidConfig
                }
                if atRoot && ["features", #""features""#, "'features'"].contains(key) {
                    // An inline table can't be safely extended by adding a second section.
                    throw ConfigError.invalidConfig
                }
                if (inFeatures && ["hooks", #""hooks""#, "'hooks'"].contains(key))
                    || (atRoot && key == "features.hooks") {
                    guard assignment.count == 2, assignment.last == "true" else {
                        throw ConfigError.codexHooksDisabled
                    }
                    return (original, nil)
                }
            }
        }
        if let featuresHeader {
            lines.insert("hooks = true", at: featuresHeader + 1)
            return (original, Data(lines.joined(separator: "\n").utf8))
        }
        let separator = text.isEmpty ? "" : (text.hasSuffix("\n") ? "\n" : "\n\n")
        return (original, Data((text + separator + "[features]\nhooks = true\n").utf8))
    }
}
