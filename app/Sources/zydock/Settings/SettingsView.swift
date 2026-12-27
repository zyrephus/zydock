import SwiftUI
import AppKit
import Carbon

enum SettingsPane: String, CaseIterable, Identifiable {
    case general
    case appearance
    case modules
    case integrations
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .modules: return "Modules"
        case .integrations: return "Integrations"
        case .about: return "About"
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "sparkles"
        case .modules: return "square.grid.2x2"
        case .integrations: return "bolt.horizontal.circle"
        case .about: return "info.circle"
        }
    }
}

@MainActor
struct SettingsView: View {
    @State private var selectedPane: SettingsPane
    @ObservedObject private var updater: UpdateManager = .shared

    init(pane: SettingsPane = .general) {
        _selectedPane = State(initialValue: pane)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 196)

            Rectangle()
                .fill(ZydockChrome.border)
                .frame(width: 1)

            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ZydockChrome.windowBackground)
        }
        .frame(width: 740, height: 520)
        .preferredColorScheme(.dark)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        ZStack {
            VisualEffectBackground(material: .sidebar, blendingMode: .behindWindow)
            ZydockChrome.sidebarBackground.opacity(0.55)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    AppIconView(size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("zydock")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(ZydockChrome.primaryText)
                        Text("v\(updater.currentVersion)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(ZydockChrome.tertiaryText)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 38)
                .padding(.bottom, 18)

                VStack(spacing: 3) {
                    ForEach(SettingsPane.allCases) { pane in
                        sidebarItem(pane)
                    }
                }
                .padding(.horizontal, 10)

                Spacer()

                Rectangle()
                    .fill(ZydockChrome.border)
                    .frame(height: 1)
                    .padding(.horizontal, 14)

                Button {
                    NSApp.terminate(nil)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "power")
                            .font(.system(size: 12, weight: .medium))
                        Text("Quit zydock")
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(ZydockChrome.secondaryText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
            }
        }
    }

    private func sidebarItem(_ pane: SettingsPane) -> some View {
        let isSelected = selectedPane == pane
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                selectedPane = pane
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: pane.icon)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                Text(pane.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                Spacer()
                if pane == .general || pane == .about, case .available = updater.state {
                    Circle()
                        .fill(ZydockChrome.success)
                        .frame(width: 6, height: 6)
                }
            }
            .foregroundStyle(isSelected ? ZydockChrome.primaryText : ZydockChrome.secondaryText)
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.11) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Detail Pane

    private var detailPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(selectedPane.title)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(ZydockChrome.primaryText)
                    Text(paneSubtitle)
                        .font(.system(size: 12.5))
                        .foregroundStyle(ZydockChrome.secondaryText)
                }
                .padding(.bottom, 2)

                switch selectedPane {
                case .general: GeneralSettingsPane()
                case .appearance: AppearanceSettingsPane()
                case .modules: ModulesSettingsPane()
                case .integrations: IntegrationsSettingsPane()
                case .about: AboutSettingsPane()
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 26)
            .padding(.bottom, 28)
        }
        .scrollIndicators(.hidden)
    }

    private var paneSubtitle: String {
        switch selectedPane {
        case .general: return "Startup, shortcuts, behavior, and software updates."
        case .appearance: return "Customize how the expanded notch looks on your display."
        case .modules: return "Enable or disable tabs. Disabled modules stop all background work."
        case .integrations: return "Connect coding agents and manage macOS permissions."
        case .about: return "Version information, onboarding, and project links."
        }
    }
}

// MARK: - General Pane

@MainActor
private struct GeneralSettingsPane: View {
    @State private var currentKeyCode: UInt32 = HotkeyManager.defaultKeyCode
    @State private var currentModifiers: UInt32 = HotkeyManager.defaultModifiers
    @State private var conflicts: [String] = []
    @State private var shortcutDisplay: String = ""

    @ObservedObject private var registry: ModuleRegistry = .shared
    @ObservedObject private var loginItem: LaunchAtLoginManager = .shared

    @AppStorage("weatherUnit") private var weatherUnit: String = TemperatureUnit.fahrenheit.rawValue
    @AppStorage(DefaultTab.key) private var defaultTabID: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                SettingsSectionHeader(title: "Startup")
                SettingsCard {
                    SettingsRow(
                        title: "Launch at Login",
                        subtitle: loginItem.requiresApproval
                            ? "Requires approval in macOS Login Items."
                            : "Start zydock automatically when you log in.",
                        icon: "arrow.up.right.circle"
                    ) {
                        HStack(spacing: 8) {
                            if loginItem.requiresApproval {
                                Button("Open Login Items") {
                                    loginItem.openLoginItemsSettings()
                                }
                                .buttonStyle(ZydockActionButtonStyle())
                            }
                            Toggle("", isOn: Binding(
                                get: { loginItem.isEnabled },
                                set: { loginItem.setEnabled($0) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }
                    }

                    if let err = loginItem.lastError {
                        SettingsDivider()
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(ZydockChrome.warning)
                            Text(err)
                                .font(.system(size: 11.5))
                                .foregroundStyle(ZydockChrome.secondaryText)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                SettingsSectionHeader(title: "Keyboard Shortcut")
                SettingsCard {
                    SettingsRow(
                        title: "Toggle Notch",
                        subtitle: "Pin the notch open or collapse it from anywhere.",
                        icon: "command"
                    ) {
                        HStack(spacing: 8) {
                            ShortcutRecorderView(
                                currentDisplay: shortcutDisplay,
                                onRecord: { keyCode, modifiers in
                                    let newConflicts = HotkeyManager.shared.register(keyCode: keyCode, modifiers: modifiers)
                                    currentKeyCode = keyCode
                                    currentModifiers = modifiers
                                    conflicts = newConflicts
                                    shortcutDisplay = HotkeyManager.displayString(keyCode: keyCode, modifiers: modifiers)
                                }
                            )
                            .frame(width: 126, height: 28)

                            Button("Reset") {
                                let kc = HotkeyManager.defaultKeyCode
                                let mod = HotkeyManager.defaultModifiers
                                let newConflicts = HotkeyManager.shared.register(keyCode: kc, modifiers: mod)
                                currentKeyCode = kc
                                currentModifiers = mod
                                conflicts = newConflicts
                                shortcutDisplay = HotkeyManager.displayString(keyCode: kc, modifiers: mod)
                            }
                            .buttonStyle(ZydockActionButtonStyle())
                        }
                    }

                    if !conflicts.isEmpty {
                        SettingsDivider()
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(ZydockChrome.warning)
                            Text("Conflicts with: \(conflicts.joined(separator: ", "))")
                                .font(.system(size: 11.5))
                                .foregroundStyle(ZydockChrome.warning)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                SettingsSectionHeader(title: "Behavior")
                SettingsCard {
                    SettingsRow(
                        title: "Default Tab",
                        subtitle: "Which tab opens each time the notch expands.",
                        icon: "rectangle.topthird.inset.filled"
                    ) {
                        Picker("", selection: $defaultTabID) {
                            Text("Last used").tag("")
                            ForEach(registry.tabs) { tab in
                                Text(tab.title).tag(tab.id)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 140)
                    }

                    SettingsDivider()

                    SettingsRow(
                        title: "Weather Unit",
                        subtitle: "Temperature scale shown in the top bar.",
                        icon: "thermometer.medium"
                    ) {
                        Picker("", selection: $weatherUnit) {
                            ForEach(TemperatureUnit.allCases) { unit in
                                Text(unit.label).tag(unit.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 110)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                SettingsSectionHeader(title: "Software Updates")
                UpdateStatusCard()
            }
        }
        .onAppear {
            loadCurrentShortcut()
            loginItem.refresh()
        }
    }

    private func loadCurrentShortcut() {
        let kc = UserDefaults.standard.integer(forKey: "hotkeyKeyCode")
        let mod = UserDefaults.standard.integer(forKey: "hotkeyModifiers")
        currentKeyCode = kc != 0 ? UInt32(kc) : HotkeyManager.defaultKeyCode
        currentModifiers = mod != 0 ? UInt32(mod) : HotkeyManager.defaultModifiers
        shortcutDisplay = HotkeyManager.displayString(keyCode: currentKeyCode, modifiers: currentModifiers)
    }
}

// MARK: - Appearance Pane

@MainActor
private struct AppearanceSettingsPane: View {
    @AppStorage(NotchBackground.key) private var notchBackground = NotchBackground.initial
    @AppStorage(NotchGlassAppearance.tintRGBKey) private var glassTintRGB = NotchGlassAppearance.defaultTintRGB
    @AppStorage(NotchGlassAppearance.tintOpacityKey) private var glassTintOpacity = NotchGlassAppearance.defaultTintOpacity
    @AppStorage(NotchGlassAppearance.notchShadeKey) private var notchShade = NotchGlassAppearance.defaultNotchShade

    private var tintColorBinding: Binding<Color> {
        Binding(
            get: { NotchGlassAppearance.tintColor(for: glassTintRGB) },
            set: { newColor in
                if let rgb = NotchGlassAppearance.tintRGB(for: newColor) {
                    glassTintRGB = rgb
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                SettingsSectionHeader(title: "Notch Surface")
                HStack(spacing: 12) {
                    surfaceOptionCard(
                        background: .liquidGlass,
                        title: "Liquid Glass",
                        subtitle: "Translucent macOS 26 lens with soft rim highlights."
                    )
                    surfaceOptionCard(
                        background: .black,
                        title: "Solid Black",
                        subtitle: "Pure matte black that blends seamlessly with the bezel."
                    )
                }
            }

            if notchBackground == .liquidGlass {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsSectionHeader(title: "Liquid Glass Tuning")
                    SettingsCard {
                        SettingsRow(
                            title: "Tint Color",
                            subtitle: "Color cast blended behind notch content."
                        ) {
                            ColorPicker("", selection: tintColorBinding, supportsOpacity: false)
                                .labelsHidden()
                        }
                        SettingsDivider()
                        glassSliderRow(
                            title: "Tint Opacity",
                            subtitle: "Strength of the glass tint behind notch content.",
                            value: $glassTintOpacity
                        )
                        SettingsDivider()
                        glassSliderRow(
                            title: "Notch Shading",
                            subtitle: "Dark falloff around the camera housing.",
                            value: $notchShade
                        )
                    }
                }
            }

            #if DEBUG
            VStack(alignment: .leading, spacing: 0) {
                SettingsSectionHeader(title: "Developer", detail: "Debug builds only")
                SettingsCard {
                    SettingsRow(
                        title: "Animation Lab",
                        subtitle: "Inspect and tune notch springs, timing, and placements.",
                        icon: "wand.and.stars"
                    ) {
                        Button("Open Lab") {
                            AnimationLabWindowController.shared.show()
                        }
                        .buttonStyle(ZydockActionButtonStyle())
                    }
                }
            }
            #endif
        }
    }

    private func surfaceOptionCard(background: NotchBackground, title: String, subtitle: String) -> some View {
        let isSelected = notchBackground == background
        return Button {
            withAnimation(.easeOut(duration: 0.16)) {
                notchBackground = background
            }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .top) {
                    LinearGradient(
                        colors: background == .liquidGlass
                            ? [Color(red: 0.17, green: 0.24, blue: 0.36), Color(red: 0.12, green: 0.14, blue: 0.20)]
                            : [Color(white: 0.16), Color(white: 0.10)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(background == .liquidGlass ? Color.black.opacity(0.38) : Color.black)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: background == .liquidGlass
                                            ? [.clear, .white.opacity(0.45)]
                                            : [.clear, .white.opacity(0.08)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 1.2
                                )
                        )
                        .frame(width: 146, height: 48)
                        .offset(y: -8)
                }
                .frame(height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ZydockChrome.primaryText)
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(ZydockChrome.secondaryText)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(isSelected ? Color.white : ZydockChrome.tertiaryText)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? ZydockChrome.cardElevated : ZydockChrome.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? Color.white.opacity(0.42) : ZydockChrome.border, lineWidth: isSelected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func glassSliderRow(title: String, subtitle: String, value: Binding<Double>) -> some View {
        SettingsRow(title: title, subtitle: subtitle) {
            HStack(spacing: 10) {
                Slider(value: value, in: 0...1)
                    .labelsHidden()
                    .frame(width: 140)
                Text(value.wrappedValue, format: .percent.precision(.fractionLength(0)))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(ZydockChrome.secondaryText)
                    .frame(width: 38, alignment: .trailing)
            }
        }
    }
}

// MARK: - Modules Pane

@MainActor
private struct ModulesSettingsPane: View {
    @ObservedObject private var registry: ModuleRegistry = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard {
                ForEach(Array(registry.all.enumerated()), id: \.element.id) { index, module in
                    if index > 0 { SettingsDivider() }
                    SettingsRow(
                        title: module.title,
                        subtitle: description(for: module.id),
                        icon: module.icon
                    ) {
                        Toggle("", isOn: Binding(
                            get: { registry.isEnabled(module.id) },
                            set: { registry.setEnabled(module.id, $0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }
            }

            Text("The Home tab (Now Playing & Calendar) is always available.")
                .font(.system(size: 11.5))
                .foregroundStyle(ZydockChrome.tertiaryText)
                .padding(.horizontal, 4)
        }
    }

    private func description(for moduleID: String) -> String {
        switch moduleID {
        case "tray": return "Drop files and images into the notch, pin items, and browse clipboard history."
        case "claudeCode": return "Live coding session status, permission alerts, and completion peeks."
        case "system": return "Real-time CPU, memory, and system metrics at a glance."
        default: return "Enable this tab in the expanded notch."
        }
    }
}

// MARK: - Integrations Pane

@MainActor
private struct IntegrationsSettingsPane: View {
    @State private var confirmsRemoval = false
    @ObservedObject private var integrations = AgentIntegrations.shared
    @ObservedObject private var permissions: PermissionsManager = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    SettingsSectionHeader(title: "Coding Agents")
                    Spacer()
                    Button("Refresh") {
                        integrations.refresh()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ZydockChrome.secondaryText)
                    .padding(.bottom, 6)
                }

                SettingsCard {
                    ForEach(Array(integrations.statuses.enumerated()), id: \.element.id) { index, info in
                        if index > 0 { SettingsDivider() }
                        agentRow(info)
                    }
                }

                if integrations.canRemoveHooks {
                    Button("Remove All Agent Hooks", role: .destructive) {
                        confirmsRemoval = true
                    }
                    .buttonStyle(ZydockActionButtonStyle())
                    .padding(.top, 10)
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                SettingsSectionHeader(title: "macOS Permissions")
                SettingsCard {
                    permissionRow(
                        title: "Calendar",
                        subtitle: "Show upcoming events on the Home tab.",
                        icon: "calendar",
                        status: permissions.calendar,
                        onAction: { permissions.requestCalendar() },
                        onOpenSettings: { permissions.openCalendarSettings() }
                    )
                    SettingsDivider()
                    permissionRow(
                        title: "Location",
                        subtitle: "Fetch local weather for the top bar.",
                        icon: "location.fill",
                        status: permissions.location,
                        onAction: { permissions.requestLocation() },
                        onOpenSettings: { permissions.openLocationSettings() }
                    )
                    SettingsDivider()
                    permissionRow(
                        title: "Camera",
                        subtitle: "On-demand live preview for Quick Mirror.",
                        icon: "camera.fill",
                        status: permissions.camera,
                        onAction: { permissions.requestCamera() },
                        onOpenSettings: { permissions.openCameraSettings() }
                    )
                    SettingsDivider()
                    permissionRow(
                        title: "Files & Folders",
                        subtitle: "Watch your screenshots folder for the Tray.",
                        icon: "folder.fill",
                        status: permissions.files,
                        onAction: { permissions.requestFiles() },
                        onOpenSettings: { permissions.openFilesSettings() }
                    )
                    SettingsDivider()
                    permissionRow(
                        title: "Music",
                        subtitle: "Control playback in Apple Music and Spotify.",
                        icon: "music.note",
                        status: permissions.automation,
                        onAction: { permissions.requestAutomation() },
                        onOpenSettings: { permissions.openAutomationSettings() }
                    )
                }
            }
        }
        .onAppear {
            permissions.refreshAll()
            integrations.refresh()
        }
        .confirmationDialog("Remove all zydock agent hooks?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Remove All Agent Hooks", role: .destructive) {
                integrations.disconnectAll()
            }
        } message: {
            Text("This disconnects agents and removes zydock’s hooks from their configuration files.")
        }
    }

    private func agentRow(_ info: AgentHookInfo) -> some View {
        HStack(spacing: 12) {
            Image(info.agent.assetName)
                .resizable()
                .renderingMode(.template)
                .scaledToFit()
                .foregroundStyle(ZydockChrome.primaryText.opacity(0.85))
                .frame(width: 16, height: 16)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(info.agent.displayName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ZydockChrome.primaryText)
                Text(info.agent.configPathDisplay)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(ZydockChrome.tertiaryText)
                if let error = info.error {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(ZydockChrome.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 8)

            StatusPill(
                text: info.status.label,
                tone: info.status == .connected ? .positive : (info.status == .detectedNotHooked ? .warning : .neutral)
            )

            if [.detectedNotHooked, .unapproved, .needsRepair, .connected].contains(info.status) {
                Button(info.status == .connected || info.status == .needsRepair ? "Repair" : "Connect") {
                    integrations.connect([info.agent])
                }
                .buttonStyle(ZydockActionButtonStyle(prominent: info.status != .connected))
            }

            if [.connected, .needsRepair, .unapproved, .cleanupNeeded].contains(info.status) {
                Button(info.status == .cleanupNeeded ? "Retry Cleanup" : "Disconnect") {
                    integrations.disconnect(info.agent)
                }
                .buttonStyle(ZydockActionButtonStyle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        icon: String,
        status: PermissionsManager.Status,
        onAction: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) -> some View {
        SettingsRow(title: title, subtitle: subtitle, icon: icon) {
            HStack(spacing: 8) {
                StatusPill(
                    text: status.label,
                    tone: status == .authorized ? .positive : (status == .denied ? .warning : .neutral)
                )

                switch status {
                case .notDetermined:
                    Button("Allow", action: onAction)
                        .buttonStyle(ZydockActionButtonStyle(prominent: true))
                case .denied:
                    Button("Open Settings", action: onOpenSettings)
                        .buttonStyle(ZydockActionButtonStyle())
                case .authorized:
                    EmptyView()
                }
            }
        }
    }
}

// MARK: - About Pane

@MainActor
private struct AboutSettingsPane: View {
    @ObservedObject private var updater: UpdateManager = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard {
                HStack(spacing: 16) {
                    AppIconView(size: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("zydock")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(ZydockChrome.primaryText)
                            Text("v\(updater.currentVersion) (\(updater.buildNumber))")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(ZydockChrome.tertiaryText)
                        }
                        Text("Finally, a reason for the notch.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(ZydockChrome.secondaryText)
                    }
                    Spacer()
                }
                .padding(16)
            }

            VStack(alignment: .leading, spacing: 0) {
                SettingsSectionHeader(title: "Software Updates")
                UpdateStatusCard()
            }

            VStack(alignment: .leading, spacing: 0) {
                SettingsSectionHeader(title: "Links & Setup")
                SettingsCard {
                    SettingsRow(
                        title: "Welcome & Onboarding",
                        subtitle: "Walk through quick setup and permissions again.",
                        icon: "hand.wave"
                    ) {
                        Button("Replay Onboarding") {
                            OnboardingWindowController.shared.show(isReplay: true)
                        }
                        .buttonStyle(ZydockActionButtonStyle())
                    }
                    SettingsDivider()
                    HStack(spacing: 12) {
                        GitHubMark()
                            .fill(ZydockChrome.primaryText.opacity(0.85))
                            .frame(width: 14, height: 14)
                            .frame(width: 28, height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.white.opacity(0.06))
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text("GitHub")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(ZydockChrome.primaryText)
                            Text("github.com/zyrephus/zydock")
                                .font(.system(size: 11.5))
                                .foregroundStyle(ZydockChrome.secondaryText)
                        }

                        Spacer(minLength: 12)

                        Button("Open") {
                            if let url = URL(string: "https://github.com/zyrephus/zydock") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(ZydockActionButtonStyle())
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    SettingsDivider()
                    SettingsRow(
                        title: "Releases & Changelog",
                        subtitle: "View release history on GitHub.",
                        icon: "tag"
                    ) {
                        Button("Open") {
                            if let url = URL(string: "https://github.com/zyrephus/zydock/releases") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(ZydockActionButtonStyle())
                    }
                }
            }
        }
    }
}

// MARK: - Shared Update Card

@MainActor
private struct UpdateStatusCard: View {
    @ObservedObject private var updater: UpdateManager = .shared

    var body: some View {
        SettingsCard {
            SettingsRow(
                title: updateTitle,
                subtitle: updateSubtitle,
                icon: "arrow.triangle.2.circlepath"
            ) {
                updateTrailing
            }

            if case .downloading(let progress) = updater.state {
                SettingsDivider()
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                    Text("Downloading update… \(Int(progress * 100))%")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(ZydockChrome.secondaryText)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private var updateTitle: String {
        switch updater.state {
        case .available(let info): return "Update Available — v\(info.version)"
        case .upToDate: return "You're Up to Date"
        case .checking: return "Checking for Updates…"
        case .downloading: return "Downloading Update…"
        case .installing: return "Installing Update…"
        case .error: return "Update Check"
        case .idle: return "Version \(updater.currentVersion)"
        }
    }

    private var updateSubtitle: String {
        switch updater.state {
        case .available:
            return "A newer release of zydock is ready to install."
        case .upToDate:
            return "zydock v\(updater.currentVersion) is the latest release."
        case .checking:
            return "Contacting GitHub Releases…"
        case .downloading:
            return "Fetching the latest release package."
        case .installing:
            return "Applying update and restarting zydock…"
        case .error(let msg):
            return msg
        case .idle:
            if let last = updater.lastChecked {
                return "Last checked \(last.formatted(.relative(presentation: .named)))."
            }
            return "Check GitHub Releases for newer versions."
        }
    }

    @ViewBuilder
    private var updateTrailing: some View {
        switch updater.state {
        case .idle, .upToDate, .error:
            Button("Check for Updates") {
                updater.checkForUpdates()
            }
            .buttonStyle(ZydockActionButtonStyle())
        case .checking, .downloading, .installing:
            ProgressView()
                .controlSize(.small)
        case .available(let info):
            HStack(spacing: 8) {
                Button("Release Notes") {
                    NSWorkspace.shared.open(info.htmlURL)
                }
                .buttonStyle(ZydockActionButtonStyle())
                Button("Update & Restart") {
                    updater.installAvailableUpdate()
                }
                .buttonStyle(ZydockActionButtonStyle(prominent: true))
            }
        }
    }
}
