import SwiftUI
import AppKit

@MainActor
struct OnboardingView: View {
    var isReplay: Bool = false
    var onComplete: () -> Void

    @State private var step: Int = 0
    @State private var agentStatuses: [AgentHookInfo] = []

    @ObservedObject private var loginItem: LaunchAtLoginManager = .shared
    @ObservedObject private var permissions: PermissionsManager = .shared

    private let totalSteps = 3

    private var currentShortcutDisplay: String {
        let kc = UserDefaults.standard.integer(forKey: "hotkeyKeyCode")
        let mod = UserDefaults.standard.integer(forKey: "hotkeyModifiers")
        let keyCode = kc != 0 ? UInt32(kc) : HotkeyManager.defaultKeyCode
        let modifiers = mod != 0 ? UInt32(mod) : HotkeyManager.defaultModifiers
        return HotkeyManager.displayString(keyCode: keyCode, modifiers: modifiers)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                switch step {
                case 0:
                    welcomeStep
                        .transition(.asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .leading).combined(with: .opacity)
                        ))
                case 1:
                    quickSetupStep
                        .transition(.asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .leading).combined(with: .opacity)
                        ))
                default:
                    readyStep
                        .transition(.asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .leading).combined(with: .opacity)
                        ))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 32)
            .padding(.top, 36)
            .padding(.bottom, 16)

            Rectangle()
                .fill(ZydockChrome.border)
                .frame(height: 1)

            footer
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .frame(width: 540, height: 550)
        .background(ZydockChrome.windowBackground)
        .preferredColorScheme(.dark)
        .onAppear {
            loginItem.refresh()
            permissions.refreshAll()
            agentStatuses = HookInstaller.allStatuses()
        }
    }

    // MARK: - Step 1: Welcome

    private var welcomeStep: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 0)

            VStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 82, height: 82)
                        .blur(radius: 14)
                    AppIconView(size: 64)
                }

                VStack(spacing: 5) {
                    Text("Welcome to zydock")
                        .font(.system(size: 23, weight: .semibold))
                        .foregroundStyle(ZydockChrome.primaryText)
                    Text("Finally, a reason for the notch.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(ZydockChrome.secondaryText)
                }
            }

            SettingsCard {
                SettingsRow(
                    title: "Launch at Login",
                    subtitle: "Keep zydock ready in your notch after restarting.",
                    icon: "arrow.up.right.circle"
                ) {
                    Toggle("", isOn: Binding(
                        get: { loginItem.isEnabled },
                        set: { loginItem.setEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: - Step 2: Quick Setup

    private var quickSetupStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Connect what you use")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(ZydockChrome.primaryText)
                Text("Everything here is optional. You can change these anytime in Settings.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(ZydockChrome.secondaryText)
            }

            SettingsCard {
                SettingsRow(
                    title: "Calendar",
                    subtitle: "Show upcoming meetings and events on Home.",
                    icon: "calendar"
                ) {
                    permissionControl(
                        status: permissions.calendar,
                        onAllow: { permissions.requestCalendar() },
                        onOpenSettings: { permissions.openCalendarSettings() }
                    )
                }

                SettingsDivider()

                SettingsRow(
                    title: "Weather",
                    subtitle: "Use your approximate location for local conditions.",
                    icon: "cloud.sun.fill"
                ) {
                    permissionControl(
                        status: permissions.location,
                        prompt: permissions.locationPrompt,
                        onAllow: { permissions.requestLocation() },
                        onOpenSettings: { permissions.openLocationSettings() }
                    )
                }

                SettingsDivider()

                SettingsRow(
                    title: "Camera",
                    subtitle: "On-demand live preview for Quick Mirror.",
                    icon: "camera.fill"
                ) {
                    permissionControl(
                        status: permissions.camera,
                        onAllow: { permissions.requestCamera() },
                        onOpenSettings: { permissions.openCameraSettings() }
                    )
                }

                SettingsDivider()

                SettingsRow(
                    title: "Files & Folders",
                    subtitle: "Watch your screenshots folder for the Tray.",
                    icon: "folder.fill"
                ) {
                    permissionControl(
                        status: permissions.files,
                        onAllow: { permissions.requestFiles() },
                        onOpenSettings: { permissions.openFilesSettings() }
                    )
                }

                SettingsDivider()

                SettingsRow(
                    title: "Music",
                    subtitle: "Control playback in Apple Music and Spotify.",
                    icon: "music.note"
                ) {
                    permissionControl(
                        status: permissions.automation,
                        onAllow: { permissions.requestAutomation() },
                        onOpenSettings: { permissions.openAutomationSettings() }
                    )
                }

                SettingsDivider()

                agentsOnboardingRow
            }

            Spacer(minLength: 0)
        }
    }

    private var agentsOnboardingRow: some View {
        let detected = agentStatuses.filter { $0.status != .notDetected }
        let pending = agentStatuses.filter { $0.status == .detectedNotHooked }
        let connected = agentStatuses.filter { $0.status == .connected }

        let subtitle: String = {
            if !connected.isEmpty && pending.isEmpty {
                return "Connected to \(connected.map(\.agent.displayName).joined(separator: ", "))."
            } else if !detected.isEmpty {
                return "Detected: \(detected.map(\.agent.displayName).joined(separator: ", "))."
            } else {
                return "Supports Claude Code, Codex, Grok, and Antigravity."
            }
        }()

        return SettingsRow(
            title: "Coding Agents",
            subtitle: subtitle,
            icon: "terminal.fill"
        ) {
            if !pending.isEmpty {
                Button("Connect") {
                    HookInstaller.installIfNeeded()
                    agentStatuses = HookInstaller.allStatuses()
                }
                .buttonStyle(ZydockActionButtonStyle(prominent: true))
            } else if !connected.isEmpty {
                StatusPill(text: "Connected", tone: .positive)
            } else {
                StatusPill(text: "Auto-connects", tone: .neutral)
            }
        }
    }

    @ViewBuilder
    private func permissionControl(
        status: PermissionsManager.Status,
        prompt: PermissionsManager.LocationPrompt = .ready,
        onAllow: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) -> some View {
        switch status {
        case .authorized:
            StatusPill(text: "Allowed", tone: .positive)
        case .notDetermined:
            Button(prompt.buttonTitle, action: onAllow)
                .buttonStyle(ZydockActionButtonStyle(prominent: prompt == .ready))
                .disabled(prompt == .requesting)
        case .denied:
            Button("Open Settings", action: onOpenSettings)
                .buttonStyle(ZydockActionButtonStyle())
        }
    }

    // MARK: - Step 3: Try the Notch

    private var readyStep: some View {
        VStack(spacing: 26) {
            Spacer(minLength: 0)

            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black)
                .frame(width: 156, height: 34)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                )
                .overlay {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(ZydockChrome.success)
                            .frame(width: 6, height: 6)
                        Text("zydock")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(ZydockChrome.primaryText)
                        Spacer()
                        Image(systemName: "waveform")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(ZydockChrome.secondaryText)
                    }
                    .padding(.horizontal, 12)
                }

            VStack(spacing: 12) {
                Text("You're all set")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(ZydockChrome.primaryText)
                Text("Move your cursor to the notch at the top of your screen, or press \(currentShortcutDisplay) to pin it open.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(ZydockChrome.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .frame(maxWidth: 360)
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            if step == 0 {
                Button(isReplay ? "Close" : "Skip") {
                    onComplete()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(ZydockChrome.secondaryText)
            } else {
                Button("Back") {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                        step -= 1
                    }
                }
                .buttonStyle(ZydockActionButtonStyle())
            }

            Spacer()

            // Step indicator pills
            HStack(spacing: 6) {
                ForEach(0..<totalSteps, id: \.self) { idx in
                    Capsule()
                        .fill(idx == step ? Color.white.opacity(0.9) : Color.white.opacity(0.2))
                        .frame(width: idx == step ? 18 : 6, height: 6)
                        .animation(.spring(response: 0.28, dampingFraction: 0.8), value: step)
                }
            }

            Spacer()

            if step < totalSteps - 1 {
                Button("Continue") {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                        step += 1
                    }
                }
                .buttonStyle(ZydockActionButtonStyle(prominent: true))
            } else {
                Button("Start using zydock") {
                    onComplete()
                }
                .buttonStyle(ZydockActionButtonStyle(prominent: true))
            }
        }
    }
}
