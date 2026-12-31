import AppKit
import SwiftUI

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    static let shared = OnboardingWindowController()

    private var window: NSWindow?

    func show(isReplay: Bool = false) {
        NSApp.activate(ignoringOtherApps: true)

        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let view = OnboardingView(
            isReplay: isReplay,
            onRequestCalendar: { [weak self] in self?.requestCalendarAccess() },
            onComplete: { [weak self] in
                self?.finishOnboarding()
            }
        )

        let host = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: host)
        window.title = "Welcome to zydock"
        window.setAccessibilityIdentifier("onboarding.window")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(calibratedWhite: 0.085, alpha: 1)
        window.setContentSize(NSSize(width: 540, height: 550))
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }

    private func requestCalendarAccess() {
        guard let window else { return }
        PermissionsManager.shared.requestCalendar { [weak self, weak window] in
            self?.bringToFront(window)
            // macOS can briefly reactivate the previous regular app as the TCC dialog tears down.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak window] in
                self?.bringToFront(window)
            }
        }
    }

    private func bringToFront(_ target: NSWindow?) {
        guard let target, window === target, target.isVisible else { return }
        NSApp.activate(ignoringOtherApps: true)
        target.makeKeyAndOrderFront(nil)
        target.orderFrontRegardless()
    }

    private func finishOnboarding() {
        OnboardingState.hasCompleted = true
        window?.close()
        window = nil
    }

    func windowWillClose(_ notification: Notification) {
        OnboardingState.hasCompleted = true
        window = nil
    }
}
