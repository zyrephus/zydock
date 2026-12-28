import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    func show(pane: SettingsPane? = nil) {
        NSApp.activate(ignoringOtherApps: true)

        if let window = window {
            if let pane {
                window.contentViewController = NSHostingController(rootView: SettingsView(pane: pane))
                window.setContentSize(NSSize(width: 740, height: 520))
            }
            window.makeKeyAndOrderFront(nil)
            return
        }

        let host = NSHostingController(rootView: SettingsView(pane: pane ?? .general))
        let window = NSWindow(contentViewController: host)
        window.title = "zydock Settings"
        window.setAccessibilityIdentifier("settings.window")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(calibratedWhite: 0.085, alpha: 1)
        window.setContentSize(NSSize(width: 740, height: 520))
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }

    func close() {
        window?.close()
    }
}
