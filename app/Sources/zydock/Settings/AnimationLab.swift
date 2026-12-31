#if DEBUG
import AppKit
import SwiftUI

enum AnimationLabPreset: String, CaseIterable {
    case openClose = "Open and Close"
    case switchTabs = "Switch Tabs"
    case musicPeek = "Music Peek"
    case claudePeek = "Claude Permission Peek"
    case trayDrag = "Tray Drag In and Out"
    case move = "Move"
    case moveAndOpen = "Move While Opening"
    case reverseMove = "Reverse a Move"
    case reopen = "Reopen While Closing"

    func unavailableReason(registry: ModuleRegistry) -> String? {
        switch self {
        case .switchTabs where registry.tabs.count < 2:
            return "Enable another tab in Settings to test tab switching."
        case .claudePeek where !registry.isEnabled("claudeCode"):
            return "Enable Claude Code in Settings to test this peek."
        case .trayDrag where !registry.isEnabled("tray"):
            return "Enable Tray in Settings to test drag targeting."
        default:
            return nil
        }
    }
}

struct AnimationLabPosition: Equatable {
    var x: CGFloat
    var y: CGFloat

    static let topCenter = Self(x: 0.5, y: 0)
}

struct AnimationLabPlacement {
    let display: CGSize
    let panel: CGSize

    func clamp(_ point: AnimationLabPosition) -> AnimationLabPosition {
        let inset = min(0.5, panel.width / (2 * display.width))
        let bottom = max(0, 1 - panel.height / display.height)
        return AnimationLabPosition(x: min(1 - inset, max(inset, point.x)),
                                    y: min(bottom, max(0, point.y)))
    }
}

final class AnimationLabWindowController: NSObject, NSWindowDelegate {
    static let shared = AnimationLabWindowController()
    weak var notch: NotchWindow?
    private var window: NSWindow?

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        guard let notch, let placement = notch.beginAnimationLab() else { return }
        let host = NSHostingController(rootView: AnimationLabView(notch: notch, placement: placement))
        let window = NSWindow(contentViewController: host)
        window.title = "Animation Lab"
        window.styleMask = [.titled, .closable, .resizable]
        window.minSize = CGSize(width: 450, height: 400)
        window.setContentSize(NSSize(width: 510, height: 545))
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        notch?.endAnimationLab()
        window = nil
    }
}

private struct AnimationLabView: View {
    private enum Marker: String, CaseIterable {
        case start = "Start"
        case end = "End"

        var color: Color { self == .start ? .blue : .orange }
    }

    let notch: NotchWindow
    let placement: AnimationLabPlacement
    @ObservedObject private var registry = ModuleRegistry.shared
    @State private var preset: AnimationLabPreset = .openClose
    @State private var start: AnimationLabPosition = .topCenter
    @State private var end = AnimationLabPosition(x: 0.78, y: 0.42)
    @State private var marker: Marker = .start
    @State private var timing = NotchTiming()
    @State private var useMouse = false
    @State private var importingBluetoothModel = false
    @ObservedObject private var bluetooth = BluetoothProposalStore.shared

    private var unavailableReason: String? { preset.unavailableReason(registry: registry) }

    var body: some View {
        Form {
            Section("Playback") {
                Picker("Preset", selection: $preset) {
                    ForEach(AnimationLabPreset.allCases, id: \.self) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }
                Picker("Speed", selection: $timing.rate) {
                    Text("1×").tag(1.0)
                    Text("½×").tag(0.5)
                    Text("¼×").tag(0.25)
                    Text("⅛×").tag(0.125)
                }
                .pickerStyle(.segmented)
                HStack {
                    Button("Replay") {
                        notch.replayAnimationLab(preset, start: start, end: end, timing: timing)
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(useMouse || unavailableReason != nil)
                    Button("Stop", action: resetDock)
                    Spacer()
                    Toggle("Use Mouse", isOn: $useMouse)
                }
                if useMouse {
                    Text("Hover over the dock or drag a file onto Tray to test targeting. Tray rejects drops in this mode.")
                        .foregroundStyle(.secondary)
                } else if let unavailableReason {
                    Text(unavailableReason)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Bluetooth 3D proposals") {
                Picker("Layout", selection: $bluetooth.proposal) {
                    ForEach(BluetoothProposal.allCases) { proposal in Text(proposal.rawValue).tag(proposal) }
                }
                .pickerStyle(.segmented)
                Picker("Active device", selection: $bluetooth.device) {
                    ForEach(MockBluetoothDevice.allCases) { device in Text(device.rawValue).tag(device) }
                }
                HStack {
                    Button("Connect") { bluetooth.connect() }
                    Button("Disconnect") { bluetooth.disconnect() }
                    Button("Open Bluetooth panel") { bluetooth.panelOpen = true; notch.setBluetoothProposalPreview(true) }
                    Button("Close panel") { bluetooth.panelOpen = false; notch.setBluetoothProposalPreview(false) }
                }
                Toggle("Show battery levels", isOn: $bluetooth.showBattery)
                Button("Load local USDZ model…") { importingBluetoothModel = true }
                if let url = bluetooth.customModelURL {
                    HStack {
                        Text(url.lastPathComponent).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Clear") { bluetooth.customModelURL = nil }
                            .controlSize(.small)
                    }
                }
                HStack {
                    Button("Show preview on notch") { bluetooth.triggerPeek(); notch.setBluetoothProposalPreview(true) }
                    Button("Clear preview") { bluetooth.dismissPeek(); notch.setBluetoothProposalPreview(false) }
                }
                Text("Proposal A adds a right-flank Bluetooth button. B adds a fifth-position Bluetooth shortcut. C keeps the top bar clear and uses a compact drawer trigger.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Position") {
                Picker("Move marker", selection: $marker) {
                    ForEach(Marker.allCases, id: \.self) { marker in
                        Text(marker.rawValue).tag(marker)
                    }
                }
                .pickerStyle(.segmented)
                positionMap
                HStack {
                    Button("Top Left") { place(.init(x: 0, y: 0)) }
                    Button("Top Center") { place(.topCenter) }
                    Button("Top Right") { place(.init(x: 1, y: 0)) }
                }
            }

            Section("Timing") {
                timingSlider("Open response", value: $timing.openResponse, range: 0.15...0.9)
                timingSlider("Close response", value: $timing.closeResponse, range: 0.15...0.9)
                timingSlider("Content stagger", value: $timing.contentStagger, range: 0...0.15)
                timingSlider("Move duration", value: $timing.moveDuration, range: 0.15...1.2)
                Button("Reset Timing") {
                    var defaults = NotchTiming()
                    defaults.rate = timing.rate
                    timing = defaults
                }
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $importingBluetoothModel, allowedContentTypes: [.usdz]) { result in
            if case .success(let url) = result { bluetooth.customModelURL = url }
        }
        .onChange(of: useMouse) { _, _ in resetDock() }
        .onChange(of: registry.enabledIDs) { _, _ in resetDock() }
        .onChange(of: timing) { _, _ in
            if useMouse { resetDock() }
        }
    }

    private var positionMap: some View {
        GeometryReader { geometry in
            // Leave space for the markers to sit on the display edge.
            let margin: CGFloat = 12
            let scale = min((geometry.size.width - margin * 2) / placement.display.width,
                            (geometry.size.height - margin * 2) / placement.display.height)
            let size = CGSize(width: placement.display.width * scale, height: placement.display.height * scale)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(.quaternary)
                    .frame(width: size.width, height: size.height)
                    .offset(x: margin, y: margin)
                positionMarker(.start, at: start, size: size, margin: margin)
                positionMarker(.end, at: end, size: size, margin: margin)
            }
            .frame(width: size.width + margin * 2, height: size.height + margin * 2, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                place(.init(x: (drag.location.x - margin) / size.width,
                            y: (drag.location.y - margin) / size.height), preview: false)
            }.onEnded { _ in
                if marker == .start { resetDock() }
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityRepresentation {
                let point = placement.clamp(marker == .start ? start : end)
                Slider(value: Binding(get: { point.x }, set: { place(.init(x: $0, y: point.y)) }), in: 0...1) {
                    Text("Horizontal position")
                }
                Slider(value: Binding(get: { point.y }, set: { place(.init(x: point.x, y: $0)) }), in: 0...1) {
                    Text("Vertical position")
                }
            }
        }
        .frame(height: 125)
    }

    private func positionMarker(_ marker: Marker, at position: AnimationLabPosition,
                                size: CGSize, margin: CGFloat) -> some View {
        let point = placement.clamp(position)
        return Text(marker == .start ? "S" : "E")
            .font(.caption.bold())
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(marker.color, in: Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: self.marker == marker ? 2 : 0))
            .position(x: margin + point.x * size.width, y: margin + point.y * size.height)
            .zIndex(self.marker == marker ? 1 : 0)
    }

    private func place(_ position: AnimationLabPosition, preview: Bool = true) {
        let point = placement.clamp(position)
        switch marker {
        case .start:
            guard start != point else { return }
            start = point
            if preview { resetDock() }
        case .end:
            end = point
        }
    }

    private func resetDock() {
        notch.resetAnimationLab(at: start, timing: timing, useMouse: useMouse)
    }

    private func timingSlider(_ title: String, value: Binding<Double>,
                              range: ClosedRange<Double>) -> some View {
        LabeledContent(title) {
            Slider(value: value, in: range, step: 0.005)
                .accessibilityLabel(title)
            Text("\(Int((value.wrappedValue * 1000).rounded())) ms")
                .monospacedDigit()
                .frame(width: 58, alignment: .trailing)
        }
    }
}
#endif
