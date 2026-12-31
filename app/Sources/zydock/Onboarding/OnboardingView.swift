import SwiftUI
import AppKit

@MainActor
struct OnboardingView: View {
    var isReplay: Bool = false
    var onRequestCalendar: () -> Void
    var onComplete: () -> Void

    @State private var step: Int = 0
    @State private var pagePosition: CGFloat = 0
    @State private var selectedAgents: Set<CodingAgent> = []
    @ObservedObject private var integrations = AgentIntegrations.shared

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
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    onboardingPage(welcomeStep, index: 0, width: geometry.size.width, height: geometry.size.height)
                    onboardingPage(quickSetupStep, index: 1, width: geometry.size.width, height: geometry.size.height)
                    onboardingPage(readyStep, index: 2, width: geometry.size.width, height: geometry.size.height)
                }
                .offset(x: -pagePosition * geometry.size.width)
                .animation(.spring(response: 0.3, dampingFraction: 0.86), value: pagePosition)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
                .clipped()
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
            integrations.refresh()
        }
    }

    private func onboardingPage<Content: View>(
        _ content: Content,
        index: Int,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        let distance = abs(CGFloat(index) - pagePosition)

        return content
            .frame(width: width, height: height)
            .opacity(1 - min(distance * 0.22, 0.22))
            .allowsHitTesting(index == step)
            .accessibilityHidden(index != step)
    }

    private func navigate(to destination: Int) {
        let nextStep = min(max(destination, 0), totalSteps - 1)
        guard nextStep != step else { return }

        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            step = nextStep
            pagePosition = CGFloat(nextStep)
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
                        .accessibilityIdentifier("onboarding.welcomeTitle")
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
        ScrollView {
            quickSetupContent
        }
    }

    private var quickSetupContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Connect what you use")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(ZydockChrome.primaryText)

            SettingsCard {
                agentsOnboardingRow

                SettingsDivider()

                SettingsRow(
                    title: "Calendar",
                    subtitle: "Show upcoming meetings and events on Home.",
                    icon: "calendar"
                ) {
                    permissionControl(
                        status: permissions.calendar,
                        onAllow: onRequestCalendar,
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
            }

            Spacer(minLength: 0)
        }
    }

    private var agentsOnboardingRow: some View {
        let available = integrations.statuses.filter { info in
            info.status != .notDetected
        }
        let selectable = Set(available.filter {
            [.detectedNotHooked, .unapproved, .needsRepair].contains($0.status)
        }.map(\.agent))
        let selection = selectedAgents.intersection(selectable)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Coding Agents", systemImage: "terminal.fill")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if !selectable.isEmpty {
                    Button(selection == selectable ? "Deselect All" : "Select All") {
                        selectedAgents = selection == selectable ? [] : selectable
                    }
                    .buttonStyle(.plain)
                }
            }

            if available.isEmpty {
                Text("No supported agents detected.")
                    .font(.system(size: 12))
                    .foregroundStyle(ZydockChrome.secondaryText)
            }

            ForEach(available) { info in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        if selectable.contains(info.agent) {
                            Toggle(info.agent.displayName, isOn: Binding(
                                get: { selectedAgents.contains(info.agent) },
                                set: { checked in
                                    if checked { selectedAgents.insert(info.agent) }
                                    else { selectedAgents.remove(info.agent) }
                                }
                            ))
                            .toggleStyle(.checkbox)
                        } else {
                            Text(info.agent.displayName)
                        }
                        Spacer()
                        StatusPill(text: info.status.label, tone: info.status == .connected ? .positive : .neutral)
                    }
                    if let error = info.error {
                        Text(error)
                            .font(.system(size: 11))
                            .foregroundStyle(ZydockChrome.secondaryText)
                    }
                }
            }
            if !selectable.isEmpty {
                HStack {
                    Button("Skip") {
                        selectedAgents.removeAll()
                        navigate(to: step + 1)
                    }
                    .buttonStyle(ZydockActionButtonStyle())

                    Button("Connect Selected") {
                        integrations.connect(selection)
                        selectedAgents = selection.subtracting(integrations.statuses
                            .filter { $0.status == .connected }.map(\.agent))
                    }
                    .buttonStyle(ZydockActionButtonStyle(prominent: true))
                    .disabled(selection.isEmpty)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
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
                .accessibilityIdentifier("onboarding.skip")
            } else {
                Button("Back") {
                    navigate(to: step - 1)
                }
                .buttonStyle(ZydockActionButtonStyle())
                .accessibilityIdentifier("onboarding.back")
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
                    navigate(to: step + 1)
                }
                .buttonStyle(ZydockActionButtonStyle(prominent: true))
                .accessibilityIdentifier("onboarding.continue")
            } else {
                Button("Start using zydock") {
                    onComplete()
                }
                .buttonStyle(ZydockActionButtonStyle(prominent: true))
                .accessibilityIdentifier("onboarding.finish")
            }
        }
    }
}
