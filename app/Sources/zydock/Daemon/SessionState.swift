import Foundation

enum DockState: String, Codable {
    case disconnected
    case idle
    case thinking
    case toolActive = "tool_active"
    case waitingPermission = "waiting_permission"
    /// App-side only: the session finished a turn and the user has not
    /// opened the notch since.
    case done
}

enum AgentKind: String, Codable, Equatable {
    case claude
    case antigravity
    case codex
    case grok
    case unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AgentKind(rawValue: raw.lowercased()) ?? .unknown
    }

    var assetName: String? {
        switch self {
        case .claude:      return "agent-claude"
        case .antigravity: return "agent-antigravity"
        case .codex:       return "agent-codex"
        case .grok:        return "agent-grok"
        case .unknown:     return nil
        }
    }

    var displayName: String {
        switch self {
        case .claude:      return "Claude Code"
        case .antigravity: return "Antigravity"
        case .codex:       return "Codex"
        case .grok:        return "Grok"
        case .unknown:     return "Agent"
        }
    }
}

struct StateUpdate: Codable {
    let sessionID: String
    let agent: AgentKind?
    let state: DockState
    let tool: String?
    let cwd: String?
    let ts: Int64

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case agent
        case state
        case tool
        case cwd
        case ts
    }
}

struct SessionInfo: Identifiable, Equatable {
    let id: String
    var agent: AgentKind
    var state: DockState
    var tool: String?
    var cwd: String?
    /// When the session entered its current state.
    var since: Date
    /// Arrival rank. Rows and bars keep this order in every state.
    let order: Int

    var project: String {
        guard let cwd, !cwd.isEmpty else { return "session" }
        return (cwd as NSString).lastPathComponent
    }

    var activity: String {
        switch state {
        case .disconnected:      return "offline"
        case .idle:              return "idle"
        case .thinking:          return "thinking"
        case .toolActive:        return tool ?? "running tool"
        case .waitingPermission: return "needs you"
        case .done:              return "done"
        }
    }
}

/// Holds every live Claude Code session, in arrival order.
class SessionState: ObservableObject {
    @Published var isConnected = false
    @Published var activeSessions: [SessionInfo] = []

    /// Called on the main queue with each session change. A removed session
    /// arrives with the `disconnected` state.
    var onSessionChange: ((SessionInfo) -> Void)?

    private var sessions: [String: SessionInfo] = [:]
    private var nextOrder = 0

    func update(from update: StateUpdate) {
        DispatchQueue.main.async {
            let old = self.sessions[update.sessionID]
            if update.state == .disconnected {
                self.sessions.removeValue(forKey: update.sessionID)
                if var gone = old {
                    gone.state = .disconnected
                    self.onSessionChange?(gone)
                }
            } else {
                var state = update.state
                if state == .idle, let old, old.state != .idle { state = .done }
                let info = SessionInfo(
                    id: update.sessionID,
                    agent: update.agent ?? old?.agent ?? .claude,
                    state: state,
                    tool: update.tool,
                    cwd: update.cwd ?? old?.cwd,
                    since: old?.state == state
                        ? old!.since
                        : Date(timeIntervalSince1970: Double(update.ts) / 1000),
                    order: old?.order ?? self.takeOrder()
                )
                self.sessions[update.sessionID] = info
                if info != old { self.onSessionChange?(info) }
            }
            self.isConnected = true
            self.publish()
        }
    }

    func markDaemonDisconnected() {
        DispatchQueue.main.async {
            self.sessions.removeAll()
            self.isConnected = false
            self.activeSessions = []
        }
    }

    /// The user saw the board: finished sessions go back to idle.
    func acknowledgeDone() {
        for id in sessions.keys where sessions[id]?.state == .done {
            sessions[id]?.state = .idle
        }
        publish()
    }

    private func takeOrder() -> Int {
        nextOrder += 1
        return nextOrder
    }

    private func publish() {
        let sorted = sessions.values.sorted { $0.order < $1.order }
        if sorted != activeSessions { activeSessions = sorted }
    }
}
