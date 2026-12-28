import SwiftUI
import AppKit

@main
struct zydockApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // Empty WindowGroup placeholder — settings is shown via SettingsWindowController.
        // Avoiding the SwiftUI Settings scene because it installs an app menu with
        // ⌘, / ⌘Q shortcuts and behaves unreliably in LSUIElement background apps.
        Settings { EmptyView() }
    }
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    var notchWindow: NotchWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Strip the SwiftUI-installed main menu so no implicit shortcuts (⌘, ⌘Q ⌘W…)
        // exist. The only hotkey is the user-configurable toggle.
        NSApp.mainMenu = NSMenu()

        let isUITest: Bool = {
            #if DEBUG
            return Foundation.ProcessInfo.processInfo.environment["ZYDOCK_UI_TEST"] == "1"
            #else
            return false
            #endif
        }()

        if !isUITest {
            AgentIntegrations.shared.prepareForLaunch()
            HookServer.shared.setTrackingEnabled(ModuleRegistry.shared.isEnabled(ClaudeCodeModule().id))
            HookServer.shared.start()
        }

        notchWindow = NotchWindow()
        notchWindow?.show()
        #if DEBUG
        AnimationLabWindowController.shared.notch = notchWindow
        #endif

        if !isUITest {
            HotkeyManager.shared.onTrigger = { [weak self] in
                self?.notchWindow?.togglePinned()
            }
            HotkeyManager.shared.start()
        }

        if !OnboardingState.hasCompleted {
            DispatchQueue.main.async {
                OnboardingWindowController.shared.show()
            }
        } else if AgentIntegrations.shared.consumeUpgradeNotice() {
            DispatchQueue.main.async {
                Self.showAgentUpgradeNotice()
            }
        }
    }

    private static func showAgentUpgradeNotice() {
        let alert = NSAlert()
        alert.messageText = "Choose which coding agents to connect"
        alert.informativeText = "Zydock removed its older automatic connections where possible. You can reconnect agents or retry cleanup in Integrations."
        alert.addButton(withTitle: "Open Integrations")
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            SettingsWindowController.shared.show(pane: .integrations)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        HookServer.shared.stop()
    }
}
