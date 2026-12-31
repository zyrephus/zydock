import AppKit
import Carbon
import Combine
import QuartzCore
import SwiftUI

final class NotchWindow: NSObject, NSSharingServiceDelegate {
    private var panel: NSPanel?
    private var host: NSHostingView<NotchView>?
    private var glassWindow: NotchGlassWindow?
    private var glassHost: NSHostingView<NotchGlassBackdrop>?
    private var airDropService: NSSharingService?
    private var wasPinnedBeforeAirDrop: Bool?
    private var airDropTimeout: DispatchWorkItem?
    private let airDropHoldTimeout: TimeInterval = 20

    private var screenFrame: NSRect = .zero
    private var positionOverride: CGPoint?
    private var anchor: CGPoint { positionOverride ?? CGPoint(x: screenFrame.midX, y: screenFrame.maxY) }
    private var notchH: CGFloat = 32
    private var notchW: CGFloat = 200

    // Extra width past the hardware notch to widen the hover trigger zone.
    private let earExtension: CGFloat = 45

    private var isExpanded = false
    private var pinned = false
    private let state = NotchState()

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var appActivationObserver: NSObjectProtocol?
    private var pendingCollapse: DispatchWorkItem?
    private var pendingFrameShrink: DispatchWorkItem?
    private var cancellables = Set<AnyCancellable>()
    /// Prevents sub-pixel wobble near the edge from toggling state.
    private let collapseMargin: CGFloat = 4
    private let collapseDelay: TimeInterval = 0.12

    // Cached hit zones for the current screen anchor and tab.
    private var collapsedZone: NSRect = .zero
    private var expandedHoverZone: NSRect = .zero
    /// Area around the closed notch where a file drag opens it.
    private var dragZone: NSRect = .zero
    private let dragApproach: CGFloat = 40
    /// Drag pasteboard change count at the last mouse-down. A different
    /// count while the button is held means a file drag is in progress,
    /// as opposed to a window drag or a text selection.
    private var dragChangeCountAtMouseDown = 0
    /// Lowest y the cursor can have while still being inside either zone.
    /// Used as a single-compare early-out to reject events far from the top.
    private var zoneMinY: CGFloat = 0

    #if DEBUG
    private struct LabSnapshot {
        let pinned: Bool
        let expanded: Bool
        let tab: String
    }

    private var labSnapshot: LabSnapshot?
    private var labPlayback: Task<Void, Never>?
    private var labMove: CADisplayLink?
    #endif

    func show() {
        guard let screen = Self.notchedScreen() else { return }
        screenFrame = screen.frame
        notchH = max(screen.safeAreaInsets.top, 32)
        notchW = Self.physicalNotchWidth(for: screen)

        let frame = panelFrame(collapsedFrame())

        let view = NotchView(
            notchHeight: notchH,
            notchWidth: notchW,
            earWidth: earExtension,
            state: state,
            setGlassVisible: { [weak self] visible in self?.setGlassVisible(visible) },
            requestAirDrop: { [weak self] urls in self?.shareViaAirDrop(urls) }
        )
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: frame.size)
        host.autoresizingMask = [.width, .height]
        self.host = host

        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.title = "zydock Notch"
        panel.setAccessibilityIdentifier("notch.panel")
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = host

        panel.orderFrontRegardless()
        self.panel = panel
        attachGlassBackdrop(to: panel)

        updateHoverZones()

        installMouseMonitors()
        installScreenObserver()
        installSpaceObserver()
        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, !self.isExpanded, self.state.showsGlassBackdrop else { return }
            self.finishCollapse()
        }

        state.$peek
            .removeDuplicates()
            .sink { [weak self] peek in self?.handlePeekChange(peek) }
            .store(in: &cancellables)

        // The expanded size depends on the tab; hop to the next main-queue
        // turn so the zones read the tab after it is set.
        state.$selectedTabID
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateHoverZones() }
            .store(in: &cancellables)

        #if DEBUG
        // Lets a script drive the notch for screenshots and UI smoke tests.
        // Scoped to the active bundle identifier so isolated test runs do not
        // interfere with a running Zydock instance.
        let debugNotification = Notification.Name(
            "\(Bundle.main.bundleIdentifier ?? "com.wilson.zydock").debug"
        )
        DistributedNotificationCenter.default().addObserver(
            forName: debugNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self, let command = note.object as? String else { return }
            switch command {
            case "lab:end":
                self.endAnimationLab()
                return
            case "lab:openClose":
                self.triggerDebugLabPreset(.openClose)
                return
            case "lab:switchTabs":
                self.triggerDebugLabPreset(.switchTabs)
                return
            case "lab:reopen":
                self.triggerDebugLabPreset(.reopen)
                return
            case "surface:black":
                UserDefaults.standard.set(NotchBackground.black.rawValue, forKey: NotchBackground.key)
                return
            case "surface:liquidGlass":
                UserDefaults.standard.set(NotchBackground.liquidGlass.rawValue, forKey: NotchBackground.key)
                return
            default:
                break
            }
            guard self.state.labMode == nil else { return }
            switch command {
            case "toggle":
                self.togglePinned()
            case "open":
                self.pinned = true
                if !self.isExpanded { self.expand() }
            case "close":
                self.pinned = false
                if self.isExpanded { self.collapse() }
            case "settings":
                SettingsWindowController.shared.show()
            default:
                withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                    self.state.selectedTabID = command
                }
            }
        }
        #endif
    }

    private func attachGlassBackdrop(to panel: NSPanel) {
        let window = NotchGlassWindow(contentRect: panel.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isExcludedFromWindowsMenu = true
        window.isReleasedWhenClosed = false
        window.level = panel.level
        window.collectionBehavior = panel.collectionBehavior
        window.animationBehavior = .none

        let view = NotchGlassBackdrop(notchHeight: notchH, notchWidth: notchW, earWidth: earExtension, state: state)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        glassWindow = window
        glassHost = host
    }

    private func setGlassVisible(_ visible: Bool) {
        guard let panel, let glassWindow else { return }
        if visible && state.showsGlassBackdrop {
            guard glassWindow.parent !== panel else { return }
            glassWindow.setFrame(panel.frame, display: false)
            panel.addChildWindow(glassWindow, ordered: .below)
            glassWindow.setLensEnabled(true)
        } else if glassWindow.parent === panel {
            glassWindow.setLensEnabled(false)
            panel.removeChildWindow(glassWindow)
            glassWindow.orderOut(nil)
        }
    }

    private func setPanelFrame(_ frame: NSRect, display: Bool = true) {
        panel?.setFrame(frame, display: display)
        glassWindow?.setFrame(frame, display: display)
    }

    deinit {
        airDropTimeout?.cancel()
        airDropService?.delegate = nil
        if let m = globalMonitor { NSEvent.removeMonitor(m) }
        if let m = localMonitor { NSEvent.removeMonitor(m) }
        if let o = screenObserver { NotificationCenter.default.removeObserver(o) }
        if let o = spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        if let o = appActivationObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
    }

    private func installScreenObserver() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in self?.handleScreensChanged() }
    }

    private func installSpaceObserver() {
        guard spaceObserver == nil else { return }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in self?.handleSpaceChanged() }
    }

    /// Snap any in-flight collapse (or unpinned expanded state) immediately
    /// when switching spaces so the oversized panel frame and mid-shrink
    /// notch shape don't carry over onto the destination desktop.
    private func handleSpaceChanged() {
        #if DEBUG
        if labSnapshot != nil {
            AnimationLabWindowController.shared.close()
            return
        }
        #endif
        guard !pinned else { return }
        guard isExpanded || pendingFrameShrink != nil else { return }
        cancelPendingCollapse()
        if isExpanded {
            isExpanded = false
            unregisterTabHotkeys()
            state.acknowledgesCollapse = true
            state.isExpanded = false
        }
        finishCollapse()
    }

    /// Re-pick the notched screen, refresh cached geometry, and snap the
    /// panel back into the correct spot for its current state. Without this,
    /// AppKit can reposition the borderless panel after a display
    /// connect/disconnect and the cached frames stay correct while the
    /// window drifts visually.
    private func handleScreensChanged() {
        guard let screen = Self.notchedScreen() else {
            #if DEBUG
            AnimationLabWindowController.shared.close()
            #endif
            return
        }
        screenFrame = screen.frame
        notchH = max(screen.safeAreaInsets.top, 32)
        notchW = Self.physicalNotchWidth(for: screen)
        if let host {
            var view = host.rootView
            view.notchHeight = notchH
            view.notchWidth = notchW
            host.rootView = view
        }
        if let glassHost {
            var view = glassHost.rootView
            view.notchHeight = notchH
            view.notchWidth = notchW
            glassHost.rootView = view
        }

        #if DEBUG
        if labSnapshot != nil {
            AnimationLabWindowController.shared.close()
            return
        }
        #endif
        updateHoverZones()

        setPanelFrame(settledPanelFrame())
    }

    private func installMouseMonitors() {
        guard globalMonitor == nil else { return }
        // Include drag events so expansion works while the user is dragging —
        // macOS sends *MouseDragged instead of mouseMoved while a button is held.
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .leftMouseDown
        ]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: mask
        ) { [weak self] event in self?.handleMouseEvent(event) }
        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: mask
        ) { [weak self] event in
            self?.handleMouseEvent(event)
            return event
        }
    }

    private func handleMouseEvent(_ event: NSEvent) {
        guard state.labMode != .scripted else { return }
        if event.type == .leftMouseDown {
            dragChangeCountAtMouseDown = NSPasteboard(name: .drag).changeCount
        } else {
            handleMouseMoved()
        }
    }

    /// Cleared by the first plain mouse move after the drag, which comes
    /// after the drop has been delivered.
    private func setFileDragging(_ dragging: Bool) {
        if state.isFileDragging != dragging { state.isFileDragging = dragging }
    }

    private var isFileDragActive: Bool {
        NSEvent.pressedMouseButtons & 1 != 0
            && NSPasteboard(name: .drag).changeCount != dragChangeCountAtMouseDown
    }

    private func handleMouseMoved() {
        let loc = NSEvent.mouseLocation
        if state.labMode == .mouse {
            setFileDragging(isFileDragActive)
        }

        // Coarse band reject: most mouse events happen far from the notch.
        if loc.y < zoneMinY {
            if isExpanded { scheduleCollapse() }
            return
        }

        let fileDrag = isFileDragActive
        setFileDragging(fileDrag)

        if isExpanded {
            if expandedHoverZone.contains(loc) {
                cancelPendingCollapse()
            } else {
                scheduleCollapse()
            }
        } else if collapsedZone.contains(loc)
                    || (state.peek != nil && peekFrame().contains(loc)) {
            expand()
            if fileDrag { openTrayForDrag() }
        } else if dragZone.contains(loc), fileDrag,
                  ModuleRegistry.shared.isEnabled("tray") {
            expand()
            openTrayForDrag()
        }
    }

    /// The registry check keeps the persisted tab off a disabled module.
    private func openTrayForDrag() {
        if ModuleRegistry.shared.isEnabled("tray") {
            state.selectedTabID = "tray"
        }
    }

    private func scheduleCollapse() {
        guard pendingCollapse == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.pendingCollapse = nil
            guard self.isExpanded else { return }
            if !self.expandedHoverZone.contains(NSEvent.mouseLocation) {
                self.collapse()
            }
        }
        pendingCollapse = item
        DispatchQueue.main.asyncAfter(
            deadline: .now() + state.timing.time(collapseDelay), execute: item
        )
    }

    private func cancelPendingCollapse() {
        pendingCollapse?.cancel()
        pendingCollapse = nil
    }

    private func collapsedFrame() -> NSRect {
        anchoredFrame(width: notchW + earExtension * 2, height: notchH)
    }

    private func expandedFrame(_ size: CGSize) -> NSRect {
        anchoredFrame(width: size.width, height: notchH + size.height)
    }

    private func anchoredFrame(width: CGFloat, height: CGFloat) -> NSRect {
        NSRect(x: anchor.x - width / 2, y: anchor.y - height, width: width, height: height)
    }

    /// The panel takes the largest tab's rect; the shape animates between
    /// tab sizes inside it.
    private func expandedPanelFrame() -> NSRect {
        let tray = Layout.trayExpandedSize
        let width = Layout.expandedWidth(for: tray.width, notchWidth: notchW)
        return alignedPanelFrame(expandedFrame(CGSize(width: width, height: tray.height)))
    }

    private func updateHoverZones() {
        collapsedZone = collapsedFrame()
        expandedHoverZone = expandedFrame(state.expandedSize(notchWidth: notchW))
            .insetBy(dx: -collapseMargin, dy: -collapseMargin)
        dragZone = collapsedZone.insetBy(dx: -dragApproach, dy: -dragApproach)
        zoneMinY = min(collapsedZone.minY, expandedHoverZone.minY, dragZone.minY)
    }

    private func peekFrame() -> NSRect {
        anchoredFrame(width: notchW + earExtension * 2, height: notchH + Layout.peekHeight)
    }

    /// Panel rect for a closed-state shape rect. The transparent side margins
    /// give the skip bump and its spring overshoot room to draw.
    private func panelFrame(_ shape: NSRect) -> NSRect {
        alignedPanelFrame(shape.insetBy(dx: -Layout.skipBumpWidth, dy: 0))
    }

    private func alignedPanelFrame(_ rect: NSRect) -> NSRect {
        // Round the size independently of the position so the hosted view's
        // layout is identical when the panel is restored at a different anchor.
        let width = rect.width.rounded(.up)
        let height = rect.height.rounded(.up)
        return NSRect(x: (rect.midX - width / 2).rounded(.down),
                      y: (rect.maxY - height).rounded(.down), width: width, height: height)
    }

    private func settledPanelFrame() -> NSRect {
        if isExpanded { return expandedPanelFrame() }
        return panelFrame(state.peek == nil ? collapsedFrame() : peekFrame())
    }

    /// Grow the window for the peek sliver (instant — the extra area is
    /// transparent until SwiftUI animates the shape into it).
    private func handlePeekChange(_ peek: PeekKind?) {
        guard !isExpanded else { return }
        if peek != nil {
            if state.showsGlassBackdrop {
                finishCollapse()
                return
            }
            pendingFrameShrink?.cancel()
            pendingFrameShrink = nil
            setPanelFrame(panelFrame(peekFrame()))
        } else {
            scheduleFrameShrink()
        }
    }

    // Animating the NSPanel frame re-layouts the hosting view every frame and
    // stutters. Instead the panel snaps to the expanded rect instantly (the
    // extra area is transparent, so nothing changes visually) and SwiftUI
    // animates the notch shape inside it. On collapse, the frame shrinks back
    // only after the shape animation has finished.
    private func expand(tab requestedTab: String? = nil) {
        guard !isExpanded else { return }
        cancelPendingCollapse()
        isExpanded = true
        if let tab = requestedTab ?? DefaultTab.resolved() {
            state.selectedTabID = tab
        }
        pendingFrameShrink?.cancel()
        pendingFrameShrink = nil
        setPanelFrame(expandedPanelFrame())
        state.peek = nil
        state.isExpanded = true
        state.showsGlassBackdrop = true
        if state.labMode == nil {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            registerTabHotkeys()
        }
    }

    private func collapse() {
        guard isExpanded else { return }
        if pinned { return }
        isExpanded = false
        state.acknowledgesCollapse = state.labMode == nil
        state.isExpanded = false
        unregisterTabHotkeys()
        scheduleFrameShrink()
    }

    /// Shrink the window back once the close animation has finished.
    private func scheduleFrameShrink() {
        pendingFrameShrink?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isExpanded, self.state.peek == nil else { return }
            self.finishCollapse()
        }
        pendingFrameShrink = item
        let settleTime = state.labMode == nil ? 0.5 : max(0.65, state.timing.closeResponse * 2)
        DispatchQueue.main.asyncAfter(deadline: .now() + state.timing.time(settleTime), execute: item)
    }

    private func finishCollapse() {
        pendingFrameShrink?.cancel()
        pendingFrameShrink = nil
        state.showsGlassBackdrop = false
        setGlassVisible(false)
        // Reset both SwiftUI surfaces before the shorter AppKit frame clips them.
        state.snapID &+= 1
        setPanelFrame(settledPanelFrame())
    }

    // MARK: - Tab cycling hotkeys (only registered while expanded)

    private let nextTabHotkeyID: UInt32 = 100
    private let prevTabHotkeyID: UInt32 = 101
    private let tabKeyCode: UInt32 = 48

    private func registerTabHotkeys() {
        HotkeyManager.shared.registerExtra(
            id: nextTabHotkeyID,
            keyCode: tabKeyCode,
            modifiers: UInt32(controlKey)
        ) { [weak self] in self?.cycleTab(forward: true) }

        HotkeyManager.shared.registerExtra(
            id: prevTabHotkeyID,
            keyCode: tabKeyCode,
            modifiers: UInt32(controlKey | shiftKey)
        ) { [weak self] in self?.cycleTab(forward: false) }
    }

    private func unregisterTabHotkeys() {
        HotkeyManager.shared.unregisterExtra(id: nextTabHotkeyID)
        HotkeyManager.shared.unregisterExtra(id: prevTabHotkeyID)
    }

    private func cycleTab(forward: Bool) {
        let ids = ModuleRegistry.shared.tabs.map(\.id)
        guard !ids.isEmpty else { return }
        let idx = ids.firstIndex(of: state.selectedTabID) ?? 0
        let next = forward
            ? (idx + 1) % ids.count
            : (idx - 1 + ids.count) % ids.count
        selectTab(ids[next])
    }

    private func selectTab(_ id: String) {
        withAnimation(state.timing.animation(.spring(response: 0.32, dampingFraction: 0.78))) {
            state.selectedTabID = id
        }
    }

    func togglePinned() {
        guard state.labMode == nil else { return }
        if wasPinnedBeforeAirDrop != nil {
            airDropTimeout?.cancel()
            airDropTimeout = nil
            wasPinnedBeforeAirDrop = nil
            airDropService?.delegate = nil
            airDropService = nil
        }
        pinned.toggle()
        if pinned {
            if !isExpanded { expand() }
        } else {
            collapse()
        }
    }

    private func shareViaAirDrop(_ urls: [URL]) {
        guard !urls.isEmpty,
              let service = NSSharingService(named: .sendViaAirDrop),
              service.canPerform(withItems: urls) else { return }
        if wasPinnedBeforeAirDrop == nil {
            wasPinnedBeforeAirDrop = pinned
        }
        if !pinned { pinned = true }
        if !isExpanded {
            expand(tab: "tray")
        } else {
            state.selectedTabID = "tray"
        }
        airDropService?.delegate = nil
        service.delegate = self
        airDropService = service
        scheduleAirDropTimeout(for: service)
        service.perform(withItems: urls)
    }

    private func scheduleAirDropTimeout(for service: NSSharingService) {
        airDropTimeout?.cancel()
        let item = DispatchWorkItem { [weak self, weak service] in
            guard let self, let service, self.airDropService === service else { return }
            self.finishAirDropHandoff()
        }
        airDropTimeout = item
        DispatchQueue.main.asyncAfter(deadline: .now() + airDropHoldTimeout, execute: item)
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        guard sharingService === airDropService else { return }
        finishAirDropHandoff()
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        guard sharingService === airDropService else { return }
        finishAirDropHandoff()
    }

    private func finishAirDropHandoff() {
        airDropTimeout?.cancel()
        airDropTimeout = nil
        airDropService?.delegate = nil
        airDropService = nil
        guard let wasPinnedBeforeAirDrop else { return }
        self.wasPinnedBeforeAirDrop = nil
        if !wasPinnedBeforeAirDrop {
            pinned = false
            if !expandedHoverZone.contains(NSEvent.mouseLocation) {
                collapse()
            }
        }
    }

    /// Prefer the screen that physically has a notch (safeAreaInsets.top > 0).
    /// Falls back to the built-in display, then to NSScreen.main.
    private static func notchedScreen() -> NSScreen? {
        if #available(macOS 12.0, *) {
            if let s = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) {
                return s
            }
        }
        let builtIn = NSScreen.screens.first { screen in
            guard let n = screen.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")
            ] as? CGDirectDisplayID else { return false }
            return CGDisplayIsBuiltin(n) != 0
        }
        return builtIn ?? NSScreen.main
    }

    private static func physicalNotchWidth(for screen: NSScreen) -> CGFloat {
        if #available(macOS 12.0, *),
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            let gap = right.minX - left.maxX
            if gap > 0 { return gap }
        }
        return 200
    }
}

/// The lens uses the compositor's key-window appearance while the foreground
/// panel retains its normal input behavior. This window must stay borderless
/// and omit `.nonactivatingPanel`, whose `becomeKey()` can take keyboard focus.
private final class NotchGlassWindow: NSWindow {
    private var lensEnabled = false

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func setLensEnabled(_ enabled: Bool) {
        guard enabled != lensEnabled else { return }
        lensEnabled = enabled
        if enabled {
            // The appearance only sticks once the child has been ordered in.
            DispatchQueue.main.async { [weak self] in self?.refreshLens() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.refreshLens() }
        } else {
            super.resignKey()
        }
    }

    private func refreshLens() {
        guard lensEnabled, isVisible else { return }
        super.resignKey()
        super.becomeKey()
    }

    override func resignKey() {
        if !lensEnabled { super.resignKey() }
    }

    // AppKit can revoke key appearance separately from keyboard focus when
    // another app activates. Keep that appearance on the click-through lens.
    // If this private callback changes, the material still renders as glass.
    // The separate lens-window approach is inspired by Isle (Matthew Hamilton).
    @objc(_handleResignKeyAppearanceEvent)
    private func releaseKeyAppearance() {
        if !lensEnabled { super.resignKey() }
    }
}

#if DEBUG
extension NotchWindow {
    func beginAnimationLab() -> AnimationLabPlacement? {
        guard panel != nil, labSnapshot == nil else { return nil }
        labSnapshot = LabSnapshot(pinned: pinned, expanded: isExpanded, tab: state.selectedTabID)
        unregisterTabHotkeys()
        resetAnimationLab(at: .topCenter, timing: NotchTiming(), useMouse: false)
        return animationLabPlacement
    }

    func triggerDebugLabPreset(_ preset: AnimationLabPreset) {
        if labSnapshot == nil {
            _ = beginAnimationLab()
        }
        replayAnimationLab(
            preset,
            start: .topCenter,
            end: AnimationLabPosition(x: 0.78, y: 0.42),
            timing: NotchTiming()
        )
    }

    func endAnimationLab() {
        guard let snapshot = labSnapshot else { return }
        labSnapshot = nil
        cancelLabPlayback()
        pinned = snapshot.pinned
        positionOverride = nil
        let tabs = ModuleRegistry.shared.tabs
        let tab = tabs.contains(where: { $0.id == snapshot.tab }) ? snapshot.tab : "home"
        snapLabDock(expanded: snapshot.expanded, tab: tab, timing: NotchTiming(), mode: nil)
        if isExpanded { registerTabHotkeys() }
    }

    func resetAnimationLab(at start: AnimationLabPosition, timing: NotchTiming, useMouse: Bool) {
        guard labSnapshot != nil else { return }
        cancelLabPlayback()
        pinned = false
        positionOverride = screenAnchor(for: start)
        snapLabDock(expanded: false, tab: "home", timing: timing, mode: useMouse ? .mouse : .scripted)
        if useMouse { dragChangeCountAtMouseDown = NSPasteboard(name: .drag).changeCount }
    }

    func replayAnimationLab(_ preset: AnimationLabPreset, start: AnimationLabPosition,
                            end: AnimationLabPosition, timing: NotchTiming) {
        guard labSnapshot != nil, preset.unavailableReason(registry: .shared) == nil else { return }
        resetAnimationLab(at: start, timing: timing, useMouse: false)
        labPlayback = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                // Give the hosting view a frame to present the snapped starting pose.
                try await Task.sleep(for: .milliseconds(50))
                try await self.runLabPreset(preset, start: start, end: end, timing: timing)
                self.labPlayback = nil
            } catch is CancellationError {
                // The new playback or the window close owns the dock now.
            } catch {
                assertionFailure("Unexpected animation playback error: \(error)")
            }
        }
    }

    private var animationLabPlacement: AnimationLabPlacement {
        let largest = expandedPanelFrame().size
        let collapsed = panelFrame(collapsedFrame()).size
        return AnimationLabPlacement(display: screenFrame.size,
                                     panel: CGSize(width: max(largest.width, collapsed.width),
                                                   height: max(largest.height, notchH + Layout.peekHeight)))
    }

    private func screenAnchor(for position: AnimationLabPosition) -> CGPoint {
        let point = animationLabPlacement.clamp(position)
        return CGPoint(x: screenFrame.minX + point.x * screenFrame.width,
                       y: screenFrame.maxY - point.y * screenFrame.height)
    }

    private func cancelLabPlayback() {
        labPlayback?.cancel()
        labPlayback = nil
        labMove?.invalidate()
        labMove = nil
    }

    private func snapLabDock(expanded: Bool, tab: String, timing: NotchTiming, mode: NotchState.LabMode?) {
        cancelPendingCollapse()
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            isExpanded = expanded
            state.labMode = mode
            state.timing = timing
            state.acknowledgesCollapse = false
            state.clearTransientAnimations()
            state.isFileDragging = false
            state.isTrayDropTargeted = false
            state.isMirrorOpen = false
            state.selectedTabID = tab
            state.isExpanded = expanded
            state.showsGlassBackdrop = expanded
            state.snapID &+= 1
        }
        if !expanded { setGlassVisible(false) }
        pendingFrameShrink?.cancel()
        pendingFrameShrink = nil
        setPanelFrame(settledPanelFrame())
        updateHoverZones()
    }

    @MainActor
    private func runLabPreset(_ preset: AnimationLabPreset, start: AnimationLabPosition,
                              end: AnimationLabPosition, timing: NotchTiming) async throws {
        let openSettle = max(0.9, timing.openResponse * 2, timing.contentStagger * 6 + 0.5)
        switch preset {
        case .openClose:
            expand(tab: "home")
            try await waitInLab(openSettle)
            collapse()
        case .switchTabs:
            expand(tab: "home")
            try await waitInLab(openSettle)
            let tabs = ModuleRegistry.shared.tabs
            let destination = tabs.first(where: { $0.id == "tray" }) ?? tabs.last
            if let destination, destination.id != "home" {
                selectTab(destination.id)
                try await waitInLab(0.8)
                selectTab("home")
            }
        case .musicPeek:
            state.playSkipBump()
            state.showPeek(.nowPlaying, duration: 3)
        case .claudePeek:
            let session = SessionInfo(id: "animation-lab", agent: .claude, state: .waitingPermission,
                                      tool: nil, cwd: "/Animation Lab", since: Date(), order: 0)
            state.showPeek(.agent(session), duration: 2)
        case .trayDrag:
            state.isFileDragging = true
            expand(tab: "tray")
            try await waitInLab(0.2)
            state.isTrayDropTargeted = true
            try await waitInLab(0.8)
            state.isFileDragging = false
            state.isTrayDropTargeted = false
            try await waitInLab(collapseDelay)
            collapse()
        case .move:
            animateLabMove(to: end)
        case .moveAndOpen:
            expand(tab: "home")
            animateLabMove(to: end)
        case .reverseMove:
            let size = panel?.frame.size
            animateLabMove(to: end, size: size)
            try await waitInLab(timing.moveDuration / 2)
            animateLabMove(to: start, size: size)
        case .reopen:
            expand(tab: "home")
            try await waitInLab(openSettle)
            collapse()
            try await waitInLab(timing.closeResponse / 2)
            expand(tab: "home")
        }
    }

    private func waitInLab(_ seconds: TimeInterval) async throws {
        try await Task.sleep(for: .seconds(state.timing.time(seconds)))
        try Task.checkCancellation()
    }

    private func animateLabMove(to position: AnimationLabPosition, size: CGSize? = nil) {
        labMove?.invalidate()
        let start = anchor
        let end = screenAnchor(for: position)
        guard start != end, let panel, let screen = panel.screen ?? Self.notchedScreen() else {
            labMove = nil
            return
        }
        let panelSize = size ?? panel.frame.size
        let startTime = CACurrentMediaTime()
        let duration = state.timing.time(state.timing.moveDuration)
        let callback = LabFrameCallback { [weak self] link in
            guard let self, let panel = self.panel else {
                link.invalidate()
                return
            }
            let progress = min(1, max(0, (link.targetTimestamp - startTime) / duration))
            let eased = progress * progress * (3 - 2 * progress)
            let point = CGPoint(x: start.x + (end.x - start.x) * eased,
                                y: start.y + (end.y - start.y) * eased)
            // Preserve the starting size explicitly so window rounding never accumulates.
            let origin = CGPoint(x: (point.x - panelSize.width / 2).rounded(.down),
                                 y: (point.y - panelSize.height).rounded(.down))
            self.setPanelFrame(CGRect(origin: origin, size: panelSize), display: false)
            self.positionOverride = CGPoint(x: panel.frame.midX, y: panel.frame.maxY)
            self.updateHoverZones()
            if progress == 1 {
                link.invalidate()
                self.labMove = nil
            }
        }
        // The timeline follows the display even when another window covers the dock.
        let link = screen.displayLink(target: callback, selector: #selector(LabFrameCallback.update(_:)))
        labMove = link
        link.add(to: .main, forMode: .common)
    }
}

private final class LabFrameCallback: NSObject {
    private let tick: (CADisplayLink) -> Void

    init(tick: @escaping (CADisplayLink) -> Void) {
        self.tick = tick
    }

    @objc func update(_ link: CADisplayLink) {
        tick(link)
    }
}
#endif
