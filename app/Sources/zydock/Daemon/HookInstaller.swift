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
        case .codex: return "Codex CLI"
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

    var label: String {
        switch self {
        case .notDetected: return "Not Found"
        case .detectedNotHooked: return "Detected"
        case .connected: return "Connected"
        }
    }
}

struct AgentHookInfo: Identifiable, Equatable {
    let agent: CodingAgent
    let status: AgentHookStatus
    var id: CodingAgent { agent }
}

/// Installs lifecycle hooks for Claude Code, Codex CLI, Grok CLI, and Antigravity
/// pointing at the local in-process hook server. All merges are non-destructive so
/// existing user hooks are preserved.
enum HookInstaller {
    private static let daemonBaseURL = "http://localhost:6767/events"

    static func installIfNeeded() {
        installClaudeCode()
        installCodex()
        installGrok()
        installAntigravity()
    }

    static func install(for agent: CodingAgent) {
        switch agent {
        case .claude: installClaudeCode()
        case .codex: installCodex()
        case .grok: installGrok()
        case .antigravity: installAntigravity()
        }
    }

    static func allStatuses() -> [AgentHookInfo] {
        CodingAgent.allCases.map { AgentHookInfo(agent: $0, status: status(for: $0)) }
    }

    static func status(for agent: CodingAgent) -> AgentHookStatus {
        let fm = FileManager.default
        switch agent {
        case .claude:
            let path = expand("~/.claude/settings.json")
            guard fm.fileExists(atPath: path) else { return .notDetected }
            return groupedHooksContainZydock(at: path, events: claudeEvents) ? .connected : .detectedNotHooked

        case .codex:
            let dir = expand("~/.codex")
            guard isDirectory(dir) else { return .notDetected }
            let hooksPath = (dir as NSString).appendingPathComponent("hooks.json")
            return groupedHooksContainZydock(at: hooksPath, events: codexEvents) ? .connected : .detectedNotHooked

        case .grok:
            let dir = expand("~/.grok")
            guard isDirectory(dir) else { return .notDetected }
            let hooksPath = (dir as NSString).appendingPathComponent("hooks/zydock.json")
            return groupedHooksContainZydock(at: hooksPath, events: grokEvents) ? .connected : .detectedNotHooked

        case .antigravity:
            let dir = expand("~/.gemini")
            guard isDirectory(dir) else { return .notDetected }
            let hooksPath = (dir as NSString).appendingPathComponent("config/hooks.json")
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: hooksPath)),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  root["zydock"] is [String: Any] else {
                return .detectedNotHooked
            }
            return .connected
        }
    }

    private static func groupedHooksContainZydock(at path: String, events: [String]) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = root["hooks"] as? [String: Any] else {
            return false
        }
        return events.contains { name in
            guard let entries = hooks[name] as? [[String: Any]] else { return false }
            return entries.contains { isZydockHookEntry($0) }
        }
    }

    // MARK: - Claude Code (~/.claude/settings.json)

    private static let claudeEvents = [
        "SessionStart", "SessionEnd", "UserPromptSubmit",
        "PreToolUse", "PostToolUse", "PostToolUseFailure",
        "PermissionDenied", "Stop",
    ]

    private static func installClaudeCode() {
        let path = expand("~/.claude/settings.json")
        guard FileManager.default.fileExists(atPath: path) else { return }

        let targetURL = "\(daemonBaseURL)/claude"
        mergeGroupedHooksFile(
            at: path,
            events: claudeEvents,
            includePermissionNotification: true,
            targetURL: targetURL,
            label: "Claude Code"
        )
    }

    // MARK: - Codex CLI (~/.codex/hooks.json + ~/.codex/config.toml)

    private static let codexEvents = [
        "SessionStart", "SessionEnd", "UserPromptSubmit",
        "PreToolUse", "PostToolUse", "PermissionRequest", "Stop",
    ]

    private static func installCodex() {
        let dir = expand("~/.codex")
        guard isDirectory(dir) else { return }

        let command = curlCommand(for: "codex")

        let hooksPath = (dir as NSString).appendingPathComponent("hooks.json")
        mergeGroupedCommandHooksFile(
            at: hooksPath,
            events: codexEvents,
            removeEvents: ["Interrupt"],
            command: command,
            label: "Codex CLI"
        )

        enableCodexHooksFeature(configPath: (dir as NSString).appendingPathComponent("config.toml"))
    }

    /// Ensures `[features]` has `hooks = true` in `~/.codex/config.toml` without
    /// touching top-level keys (such as `notify`) or other sections.
    private static func enableCodexHooksFeature(configPath: String) {
        let fm = FileManager.default
        let existing = (try? String(contentsOfFile: configPath, encoding: .utf8)) ?? ""

        // Check if `[features]` already sets `hooks = true`
        let lines = existing.components(separatedBy: .newlines)
        var inFeatures = false
        var featuresHeaderIndex: Int?
        for (idx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                inFeatures = (trimmed == "[features]")
                if inFeatures { featuresHeaderIndex = idx }
                continue
            }
            if inFeatures {
                let uncommented = trimmed.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
                let normalized = uncommented.replacingOccurrences(of: " ", with: "")
                if normalized.hasPrefix("hooks=") {
                    // Respect explicit user setting (true or false)
                    return
                }
            }
        }

        let updated: String
        if let headerIdx = featuresHeaderIndex {
            var mutable = lines
            mutable.insert("hooks = true", at: headerIdx + 1)
            updated = mutable.joined(separator: "\n")
        } else if existing.isEmpty {
            updated = "[features]\nhooks = true\n"
        } else {
            let sep = existing.hasSuffix("\n") ? "\n" : "\n\n"
            updated = existing + sep + "[features]\nhooks = true\n"
        }

        if fm.fileExists(atPath: configPath) {
            try? existing.write(toFile: configPath + ".bak", atomically: true, encoding: .utf8)
        }
        do {
            try updated.write(toFile: configPath, atomically: true, encoding: .utf8)
            NSLog("zydock: enabled [features] hooks = true in ~/.codex/config.toml")
        } catch {
            NSLog("zydock: failed to update ~/.codex/config.toml: \(error)")
        }
    }

    // MARK: - Grok CLI (~/.grok/hooks/zydock.json)

    private static let grokEvents = [
        "SessionStart", "SessionEnd", "UserPromptSubmit",
        "PreToolUse", "PostToolUse", "PostToolUseFailure",
        "PermissionDenied", "Stop", "StopFailure",
    ]

    private static func installGrok() {
        let dir = expand("~/.grok")
        guard isDirectory(dir) else { return }

        let hooksDir = (dir as NSString).appendingPathComponent("hooks")
        do {
            try FileManager.default.createDirectory(atPath: hooksDir, withIntermediateDirectories: true)
        } catch {
            NSLog("zydock: failed to create ~/.grok/hooks: \(error)")
            return
        }

        let hooksPath = (hooksDir as NSString).appendingPathComponent("zydock.json")
        let targetURL = "\(daemonBaseURL)/grok"
        mergeGroupedHooksFile(
            at: hooksPath,
            events: grokEvents,
            includePermissionNotification: true,
            targetURL: targetURL,
            label: "Grok CLI",
            createIfMissing: true
        )
    }

    // MARK: - Antigravity (~/.gemini/config/hooks.json)

    private static func installAntigravity() {
        let geminiDir = expand("~/.gemini")
        guard isDirectory(geminiDir) else { return }

        let configDir = (geminiDir as NSString).appendingPathComponent("config")
        do {
            try FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)
        } catch {
            NSLog("zydock: failed to create ~/.gemini/config: \(error)")
            return
        }

        let hooksPath = (configDir as NSString).appendingPathComponent("hooks.json")
        let url = URL(fileURLWithPath: hooksPath)
        var root: [String: Any] = [:]

        if let data = try? Data(contentsOf: url) {
            guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                NSLog("zydock: failed to parse ~/.gemini/config/hooks.json, skipping")
                return
            }
            root = parsed
        }

        let command = curlCommand(for: "antigravity")
        let handler: [String: Any] = [
            "type": "command",
            "command": command,
            "timeout": 5,
        ]
        // Note: PreToolUse is intentionally omitted for Antigravity because its
        // PreToolUse contract requires an explicit allow/deny/ask decision and
        // treats `{}` as deny. SessionStart, PreInvocation, PostToolUse,
        // PostInvocation, and Stop provide full tracking without affecting approvals.
        let desired: [String: Any] = [
            "SessionStart": [handler],
            "PreInvocation": [handler],
            "PostInvocation": [handler],
            "Stop": [handler],
            "PostToolUse": [["matcher": "*", "hooks": [handler]]],
        ]

        if let existing = root["zydock"] as? [String: Any],
           NSDictionary(dictionary: existing).isEqual(to: desired) {
            return
        }

        if let existingData = try? Data(contentsOf: url) {
            try? existingData.write(to: url.appendingPathExtension("bak"))
        }

        root["zydock"] = desired
        writeJSON(root, to: url, label: "Antigravity")
    }

    // MARK: - Shared JSON merge helpers

    private static func curlCommand(for agent: String) -> String {
        "/bin/sh -c 'curl -sS --max-time 0.2 -X POST -H \"Content-Type: application/json\" --data-binary @- http://127.0.0.1:6767/events/\(agent) >/dev/null 2>&1; printf \"{}\\n\"'"
    }

    private static func httpHook(url: String) -> [String: Any] {
        ["type": "http", "url": url, "timeout": 5]
    }

    private static func commandHook(command: String) -> [String: Any] {
        ["type": "command", "command": command, "timeout": 5]
    }

    private static func isZydockHookEntry(_ entry: [String: Any]) -> Bool {
        guard let inner = entry["hooks"] as? [[String: Any]] else { return false }
        return inner.contains { item in
            if let url = item["url"] as? String,
               url == daemonBaseURL || url.hasPrefix(daemonBaseURL + "/")
                || url == "http://127.0.0.1:6767/events" || url.hasPrefix("http://127.0.0.1:6767/events/") {
                return true
            }
            if let cmd = item["command"] as? String {
                if (cmd.contains("zydockd") && cmd.contains(" emit "))
                    || cmd.contains("127.0.0.1:6767/events")
                    || cmd.contains("localhost:6767/events") {
                    return true
                }
            }
            return false
        }
    }

    private static func hasExactZydockCommandHook(in entries: [[String: Any]], command: String) -> Bool {
        entries.contains { entry in
            guard let inner = entry["hooks"] as? [[String: Any]] else { return false }
            return inner.contains {
                ($0["type"] as? String) == "command" && ($0["command"] as? String) == command
            }
        }
    }

    private static func mergeGroupedCommandHooksFile(
        at path: String,
        events: [String],
        removeEvents: [String],
        command: String,
        label: String
    ) {
        let url = URL(fileURLWithPath: path)
        let fm = FileManager.default
        var root: [String: Any] = [:]
        var originalData: Data?

        if fm.fileExists(atPath: path) {
            guard let data = try? Data(contentsOf: url),
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                NSLog("zydock: failed to parse \(path), skipping \(label) hooks")
                return
            }
            root = parsed
            originalData = data
        }

        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        var changed = false

        // Clean up any deprecated event keys that only contained zydock hooks
        for oldName in removeEvents {
            if let existing = hooks[oldName] as? [[String: Any]] {
                let filtered = existing.filter { !isZydockHookEntry($0) }
                if filtered.count != existing.count {
                    if filtered.isEmpty {
                        hooks.removeValue(forKey: oldName)
                    } else {
                        hooks[oldName] = filtered
                    }
                    changed = true
                }
            }
        }

        for name in events {
            let existing = (hooks[name] as? [[String: Any]]) ?? []
            let hasOtherZydock = existing.contains { isZydockHookEntry($0) } && !hasExactZydockCommandHook(in: existing, command: command)
            if hasExactZydockCommandHook(in: existing, command: command) && !hasOtherZydock {
                continue
            }
            var filtered = existing.filter { !isZydockHookEntry($0) }
            filtered.append(["hooks": [commandHook(command: command)]])
            hooks[name] = filtered
            changed = true
        }

        guard changed else { return }

        if let originalData {
            try? originalData.write(to: url.appendingPathExtension("bak"))
        }

        root["hooks"] = hooks
        writeJSON(root, to: url, label: label)
    }

    private static func hasExactZydockHook(in entries: [[String: Any]], targetURL: String, matcher: String?) -> Bool {
        entries.contains { entry in
            let entryMatcher = entry["matcher"] as? String
            guard entryMatcher == matcher,
                  let inner = entry["hooks"] as? [[String: Any]] else { return false }
            return inner.contains { ($0["url"] as? String) == targetURL }
        }
    }

    private static func mergeGroupedHooksFile(
        at path: String,
        events: [String],
        includePermissionNotification: Bool,
        targetURL: String,
        label: String,
        createIfMissing: Bool = false
    ) {
        let url = URL(fileURLWithPath: path)
        let fm = FileManager.default
        var root: [String: Any] = [:]
        var originalData: Data?

        if fm.fileExists(atPath: path) {
            guard let data = try? Data(contentsOf: url),
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                NSLog("zydock: failed to parse \(path), skipping \(label) hooks")
                return
            }
            root = parsed
            originalData = data
        } else if !createIfMissing {
            return
        }

        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        var changed = false

        for name in events {
            let existing = (hooks[name] as? [[String: Any]]) ?? []
            if hasExactZydockHook(in: existing, targetURL: targetURL, matcher: nil) {
                continue
            }
            var filtered = existing.filter { !isZydockHookEntry($0) }
            filtered.append(["hooks": [httpHook(url: targetURL)]])
            hooks[name] = filtered
            changed = true
        }

        if includePermissionNotification {
            let existing = (hooks["Notification"] as? [[String: Any]]) ?? []
            if !hasExactZydockHook(in: existing, targetURL: targetURL, matcher: "permission_prompt") {
                var filtered = existing.filter { !isZydockHookEntry($0) }
                filtered.append([
                    "matcher": "permission_prompt",
                    "hooks": [httpHook(url: targetURL)],
                ])
                hooks["Notification"] = filtered
                changed = true
            }
        }

        guard changed else { return }

        if let originalData {
            try? originalData.write(to: url.appendingPathExtension("bak"))
        }

        root["hooks"] = hooks
        writeJSON(root, to: url, label: label)
    }

    private static func writeJSON(_ object: [String: Any], to url: URL, label: String) {
        do {
            let out = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            try out.write(to: url)
            NSLog("zydock: installed \(label) hooks at \(url.path)")
        } catch {
            NSLog("zydock: failed to write \(label) hooks to \(url.path): \(error)")
        }
    }

    private static func expand(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}
