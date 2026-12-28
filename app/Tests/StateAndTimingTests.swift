import Foundation
import SwiftUI
import XCTest

final class StateAndTimingTests: XCTestCase {
    @MainActor
    func testSessionStateTransitionsOrderAndAcknowledgeDone() async {
        let state = SessionState()
        var changes: [SessionInfo] = []
        state.onSessionChange = { changes.append($0) }

        // Initial idle stays idle (does not become .done).
        state.update(from: StateUpdate(
            sessionID: "claude:a",
            agent: .claude,
            state: .idle,
            tool: nil,
            cwd: "/work/alpha",
            ts: 1_700_000_000_000
        ))
        // Second session starts thinking.
        state.update(from: StateUpdate(
            sessionID: "codex:b",
            agent: .codex,
            state: .thinking,
            tool: nil,
            cwd: "/work/beta",
            ts: 1_700_000_001_000
        ))
        await drainMainQueue()

        XCTAssertTrue(state.isConnected)
        XCTAssertEqual(state.activeSessions.map(\.id), ["claude:a", "codex:b"])
        XCTAssertEqual(state.activeSessions[0].state, .idle)
        XCTAssertEqual(state.activeSessions[0].project, "alpha")
        XCTAssertEqual(state.activeSessions[1].state, .thinking)
        XCTAssertEqual(state.activeSessions[1].activity, "thinking")

        let codexStart = state.activeSessions[1].since

        // Updating with same state preserves `since` and existing `cwd` when omitted.
        state.update(from: StateUpdate(
            sessionID: "codex:b",
            agent: .codex,
            state: .thinking,
            tool: nil,
            cwd: nil,
            ts: 1_700_000_005_000
        ))
        await drainMainQueue()
        XCTAssertEqual(state.activeSessions[1].since, codexStart)
        XCTAssertEqual(state.activeSessions[1].cwd, "/work/beta")

        // Active -> idle transitions to app-side `.done` while keeping arrival order.
        state.update(from: StateUpdate(
            sessionID: "codex:b",
            agent: .codex,
            state: .idle,
            tool: nil,
            cwd: nil,
            ts: 1_700_000_010_000
        ))
        await drainMainQueue()
        XCTAssertEqual(state.activeSessions.map(\.id), ["claude:a", "codex:b"])
        XCTAssertEqual(state.activeSessions[1].state, .done)
        XCTAssertEqual(state.activeSessions[1].activity, "done")

        // Acknowledging done transitions `.done` back to `.idle`.
        await MainActor.run {
            state.acknowledgeDone()
        }
        XCTAssertEqual(state.activeSessions[1].state, .idle)

        // Disconnecting removes the session and fires onSessionChange with `.disconnected`.
        state.update(from: StateUpdate(
            sessionID: "claude:a",
            agent: .claude,
            state: .disconnected,
            tool: nil,
            cwd: nil,
            ts: 1_700_000_020_000
        ))
        await drainMainQueue()
        XCTAssertEqual(state.activeSessions.map(\.id), ["codex:b"])
        XCTAssertEqual(changes.last?.id, "claude:a")
        XCTAssertEqual(changes.last?.state, .disconnected)

        // Daemon disconnect clears all sessions and marks disconnected.
        state.markDaemonDisconnected()
        await drainMainQueue()
        XCTAssertFalse(state.isConnected)
        XCTAssertTrue(state.activeSessions.isEmpty)
    }

    func testNotchTimingRateScalingAndAnimation() {
        let normal = NotchTiming()
        XCTAssertEqual(normal.rate, 1)
        XCTAssertEqual(normal.time(0.36), 0.36, accuracy: 0.0001)
        XCTAssertEqual(normal.animation(.linear(duration: 0.2)), .linear(duration: 0.2))
        XCTAssertEqual(normal.animation(.linear(duration: 0.2), delay: 0.05), .linear(duration: 0.2).delay(0.05))

        let fast = NotchTiming(rate: 2.0)
        XCTAssertEqual(fast.time(0.36), 0.18, accuracy: 0.0001)
        XCTAssertEqual(fast.animation(.linear(duration: 0.2)), .linear(duration: 0.2).speed(2.0))
        XCTAssertEqual(
            fast.animation(.linear(duration: 0.2), delay: 0.1),
            .linear(duration: 0.2).speed(2.0).delay(0.05)
        )

        let slow = NotchTiming(rate: 0.5)
        XCTAssertEqual(slow.time(0.25), 0.5, accuracy: 0.0001)
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
