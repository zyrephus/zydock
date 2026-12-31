import Combine
import Foundation

/// Owns the Claude Code runtime (`SessionState` wired directly to `HookServer.shared`).
/// Exists as an inert shell at all times; only allocates the real state
/// when the Claude Code module is enabled.
final class ClaudeCodeController: ObservableObject {
    @Published private(set) var sessionState: SessionState?
    /// Every session change, for the notch peek.
    let sessionChanges = PassthroughSubject<SessionInfo, Never>()

    func activate() {
        guard sessionState == nil else { return }
        let state = SessionState()
        state.onSessionChange = { [weak self, weak state] update in
            guard let self, let state, self.sessionState === state else { return }
            self.sessionChanges.send(update)
        }
        state.isConnected = HookServer.shared.isListening
        self.sessionState = state

        HookServer.shared.onUpdate = { [weak state] update in
            state?.update(from: update)
        }
        HookServer.shared.onListeningChange = { [weak state] listening in
            DispatchQueue.main.async {
                if listening {
                    state?.isConnected = true
                } else {
                    state?.markDaemonDisconnected()
                }
            }
        }

        HookServer.shared.setTrackingEnabled(true)

        for update in HookServer.shared.snapshotUpdates() {
            state.update(from: update)
        }
    }

    func deactivate() {
        HookServer.shared.onUpdate = nil
        HookServer.shared.onListeningChange = nil
        sessionState = nil
        HookServer.shared.setTrackingEnabled(false)
    }
}
