import Combine
import Foundation

/// Owns the Claude Code runtime (SessionState + WebSocketClient).
/// Exists as an inert shell at all times; only allocates the real state
/// when the Claude Code module is enabled.
final class ClaudeCodeController: ObservableObject {
    @Published private(set) var sessionState: SessionState?
    /// Every session change, for the notch peek.
    let sessionChanges = PassthroughSubject<SessionInfo, Never>()
    private var wsClient: WebSocketClient?

    func activate() {
        guard sessionState == nil else { return }
        let state = SessionState()
        state.onSessionChange = { [weak self] in self?.sessionChanges.send($0) }
        let client = WebSocketClient(state: state)
        self.sessionState = state
        self.wsClient = client
        client.connect()
    }

    func deactivate() {
        wsClient?.disconnect()
        wsClient = nil
        sessionState = nil
    }
}
