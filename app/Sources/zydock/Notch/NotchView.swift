import SwiftUI

struct NotchView: View {
    var notchHeight: CGFloat
    var notchWidth: CGFloat
    var earWidth: CGFloat
    @ObservedObject var state: NotchState
    var setGlassVisible: (Bool) -> Void

    private var expandedSize: CGSize { state.expandedSize(notchWidth: notchWidth) }
    private var expandedWidth: CGFloat { expandedSize.width }
    private var expandedHeight: CGFloat { expandedSize.height }

    @StateObject private var nowPlaying = NowPlayingManager()
    @StateObject private var metrics = MetricsPoller()
    @StateObject private var calendar = CalendarManager()
    @StateObject private var weather = WeatherManager()
    @StateObject private var ccController = ClaudeCodeController()
    @StateObject private var trayController = TrayController()
    @ObservedObject private var registry: ModuleRegistry = .shared
    #if DEBUG
    @ObservedObject private var bluetoothStore = BluetoothProposalStore.shared
    #endif

    private let shapeSideInset: CGFloat = Layout.shapeInset

    private var artSize: CGFloat { notchHeight - 10 }

    private var earInteriorWidth: CGFloat { earWidth - shapeSideInset }
    private var artLeadingPad: CGFloat {
        shapeSideInset + max(0, (earInteriorWidth - artSize) / 2) + Layout.earInwardNudge
    }
    private let rightEarSize: CGFloat = 14

    private var ccEnabled: Bool { registry.isEnabled("claudeCode") }
    private var trayEnabled: Bool { registry.isEnabled("tray") }

    /// Suppresses peeks briefly after launch so seeding the now-playing
    /// state doesn't fire a phantom track-change peek.
    @State private var peeksEnabledAfter = Date.distantFuture

    @AppStorage(NotchBackground.key) private var backgroundStyle = NotchBackground.initial
    @AppStorage(NotchGlassAppearance.tintRGBKey) private var glassTintRGB = NotchGlassAppearance.defaultTintRGB
    @AppStorage(NotchGlassAppearance.tintOpacityKey) private var glassTintOpacity = NotchGlassAppearance.defaultTintOpacity
    @AppStorage(NotchGlassAppearance.notchShadeKey) private var notchShade = NotchGlassAppearance.defaultNotchShade
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var geometry: NotchGeometry {
        NotchGeometry(height: notchHeight, width: notchWidth, earWidth: earWidth, state: state)
    }
    private var timing: NotchTiming { state.timing }
    private var collapsedWidth: CGFloat { geometry.collapsedWidth }
    private var isPeeking: Bool { geometry.isPeeking }
    private var shapeWidth: CGFloat { geometry.size.width }
    private var shapeHeight: CGFloat { geometry.size.height }
    private var showsGlass: Bool { backgroundStyle == .liquidGlass && !reduceTransparency }

    /// Inverse of the content fades — ears vanish immediately on expand and
    /// fade back in (in place — see earsLayer's fixed width) as the shape
    /// finishes closing over them.
    private var earsFade: Animation {
        state.isExpanded
            ? timing.animation(.easeIn(duration: 0.06))
            : timing.animation(.easeOut(duration: 0.2), delay: 0.26)
    }

    var body: some View {
        notchBackground
            .overlay(alignment: .top) {
                earsLayer
                    .opacity(state.isExpanded ? 0 : 1)
                    .animation(earsFade, value: state.isExpanded)
                    .allowsHitTesting(false)
                    .accessibilityHidden(state.isExpanded)
            }
            .overlay(alignment: .top) {
                // Laid out at the final expanded width so it never reflows with
                // the animating shape; the opening edge reveals it via the clip
                // while each item springs in individually (see expandedTopBar).
                expandedTopBar
                    .frame(width: expandedWidth, height: notchHeight)
                    .frame(width: shapeWidth, height: notchHeight)
                    .clipped()
                    .allowsHitTesting(state.isExpanded)
                    .accessibilityHidden(!state.isExpanded)
            }
            .overlay(alignment: .top) {
                TabContentView(
                    selectedTabID: resolvedSelectedTabID,
                    isExpanded: state.isExpanded,
                    isMirrorOpen: $state.isMirrorOpen,
                    nowPlaying: nowPlaying,
                    metrics: metrics,
                    calendar: calendar,
                    sessionState: ccController.sessionState,
                    trayManager: trayController.trayManager,
                    isTrayDropTargeted: state.isTrayDropTargeted
                )
                    // Fixed content area, so the album art etc. are at their
                    // final size/position immediately and don't grow outward.
                    // Individual components spring in via popIn inside the views.
                    .frame(width: expandedWidth, height: expandedHeight)
                    .padding(.top, notchHeight)
                    .frame(width: shapeWidth, height: shapeHeight, alignment: .top)
                    .clipShape(NotchShape(bottomCornerRadius: state.isExpanded ? Layout.expandedBottomCornerRadius : Layout.bottomCornerRadius))
                    .allowsHitTesting(state.isExpanded)
                    .accessibilityHidden(!state.isExpanded)
                    #if DEBUG
                    .overlay {
                        if state.isExpanded && bluetoothStore.proposal == .c && !state.labBluetoothVisible {
                            Button {
                                bluetoothStore.panelOpen = true
                            } label: {
                                Label("Bluetooth", systemImage: "bluetooth")
                                    .font(.system(size: 11, weight: .semibold))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 7)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 0.8))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(.leading, Layout.horizontalPadding)
                            .padding(.top, 14)
                        } else if state.labBluetoothVisible {
                            BluetoothNotchSandbox(compact: bluetoothStore.proposal == .c)
                                .frame(width: expandedWidth, height: expandedHeight)
                                .padding(.top, notchHeight)
                        }
                    }
                    #endif
            }
            .overlay(alignment: .top) {
                ZStack {
                    if isPeeking {
                        peekView
                            .transition(.opacity)
                    }
                }
                .frame(height: Layout.peekHeight)
                .padding(.top, notchHeight)
                .animation(peekFade, value: isPeeking)
                .allowsHitTesting(false)
            }
            .overlay {
                // The tray's drop target covers the whole notch shape on any
                // tab. It is the topmost layer, so the drop reaches it over
                // the tray's scroll views, and it exists only during a file
                // drag, so it never takes clicks or scrolling.
                if state.isFileDragging && trayEnabled {
                    Color.clear
                        .contentShape(Rectangle())
                        .onDrop(of: [.fileURL, .image], isTargeted: trayTarget) { providers in
                            guard state.labMode == nil else { return false }
                            guard let tray = trayController.trayManager else { return false }
                            return tray.ingestDrop(providers)
                        }
                }
            }
            .frame(width: shapeWidth, height: shapeHeight)
            .onChange(of: state.isTrayDropTargeted) { targeted in
                if targeted && trayEnabled { state.selectedTabID = "tray" }
            }
            .onChange(of: state.isFileDragging) { dragging in
                if !dragging { state.isTrayDropTargeted = false }
            }
            .animation(geometry.expansionAnimation, value: state.isExpanded)
            .animation(geometry.peekAnimation, value: isPeeking)
            .id(state.snapID)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            #if DEBUG
            .overlay(alignment: .top) {
                if bluetoothStore.peekVisible {
                    BluetoothPeekCard()
                        .padding(.top, notchHeight)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.36, dampingFraction: 0.82), value: bluetoothStore.peekVisible)
            #endif
            .allowsHitTesting(state.labMode != .scripted)
            // The notch is dark in both system appearances, so glass and
            // semantic colors resolve for dark.
            .environment(\.colorScheme, .dark)
            .environment(\.notchTiming, timing)
            .onChange(of: showsGlass && state.showsGlassBackdrop, initial: true) { _, visible in
                setGlassVisible(visible)
            }
            .onChange(of: nowPlaying.title) { newTitle in
                guard !newTitle.isEmpty, nowPlaying.isPlaying else { return }
                playSkipBump()
            }
            .onChange(of: nowPlaying.isPlaying) { playing in
                guard nowPlaying.hasMedia else { return }
                playSkipBump(thenPeek: playing)
            }
            .onReceive(ccController.sessionChanges) { handleSessionChange($0) }
            .onChange(of: state.isExpanded) { expanded in
                if !expanded {
                    if state.acknowledgesCollapse {
                        ccController.sessionState?.acknowledgeDone()
                    }
                    state.isMirrorOpen = false
                }
            }
            #if DEBUG
            .onChange(of: bluetoothStore.panelOpen) { _, isOpen in
                state.labBluetoothVisible = isOpen
            }
            .onChange(of: bluetoothStore.proposal) { _, proposal in
                state.labBluetoothProposal = proposal
            }
            .onChange(of: bluetoothStore.peekVisible, initial: true) { _, visible in
                state.labBluetoothPeekVisible = visible
            }
            #endif
            .onChange(of: state.selectedTabID) { _ in
                if state.isMirrorOpen { state.isMirrorOpen = false }
            }
            .onAppear {
                metrics.start()
                calendar.start()
                weather.start()
                syncModuleRuntimes()
                peeksEnabledAfter = Date().addingTimeInterval(1.5)
            }
            .onChange(of: registry.enabledIDs) { _ in
                syncModuleRuntimes()
                if !ccEnabled && state.selectedTabID == "claudeCode" {
                    state.selectedTabID = "home"
                }
                if !trayEnabled && state.selectedTabID == "tray" {
                    state.selectedTabID = "home"
                }
            }
    }

    private var trayTarget: Binding<Bool> {
        Binding(
            get: { state.isTrayDropTargeted },
            set: { targeted in
                if state.labMode != .scripted { state.isTrayDropTargeted = targeted }
            }
        )
    }

    // MARK: - Background

    @ViewBuilder
    private var notchBackground: some View {
        let shape = geometry.shape
        if !showsGlass {
            shape.fill(Color.black)
        } else {
            NotchGlassAppearance.tintColor(for: glassTintRGB).opacity(glassTintOpacity)
                .overlay(alignment: .top) {
                    LinearGradient(colors: [.black.opacity(0.22), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 14)
                }
                .overlay(alignment: .top) {
                    if notchShade > 0 {
                        // Extend above the panel so the blur follows the sides
                        // into its top edge without curving inward there.
                        let overhang: CGFloat = 16
                        UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12)
                            .fill(.black)
                            .frame(width: notchWidth + 20 * notchShade, height: notchHeight + 18 * notchShade + overhang)
                            .blur(radius: 12 * notchShade)
                            .offset(y: -10 * notchShade - overhang)
                    }
                }
                .overlay {
                    // Temper the native highlight, leaving a faint lower rim.
                    shape.stroke(Self.lowerRimShade, lineWidth: 4)
                    shape.stroke(Self.glassRim, lineWidth: 1)
                }
                .overlay {
                    // The closed notch and peeks keep the hardware silhouette.
                    // Reveal the glass on the same spring as the opening panel.
                    Color.black.opacity(state.isExpanded ? 0 : 1)
                }
                .clipShape(shape)
        }
    }

    private static let lowerRimShade = LinearGradient(
        stops: [
            .init(color: .clear, location: 0.8),
            .init(color: .black.opacity(0.32), location: 1)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    private static let glassRim = LinearGradient(
        stops: [
            .init(color: .clear, location: 0),
            .init(color: .white.opacity(0.05), location: 0.50),
            .init(color: .white.opacity(0.09), location: 0.82),
            .init(color: .white.opacity(0.22), location: 1)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    // MARK: - Peek

    private var peekFade: Animation {
        isPeeking
            ? timing.animation(.easeOut(duration: 0.18), delay: 0.1)
            : timing.animation(.easeIn(duration: 0.1))
    }

    /// Track change or play/pause in closed form: the notch springs wider
    /// and settles while the title peek drops, if requested.
    private func playSkipBump(thenPeek: Bool = true) {
        guard state.labMode == nil, !state.isExpanded, Date() >= peeksEnabledAfter else { return }
        state.playSkipBump()
        if thenPeek, !isAskingPeek { showPeek(.nowPlaying) }
    }

    /// A session that waits for the user holds the peek until it moves on.
    private var isAskingPeek: Bool {
        if case .agent(let session) = state.peek { return session.state == .waitingPermission }
        return false
    }

    /// The notch peeks by itself when a session needs input or finishes.
    private func handleSessionChange(_ session: SessionInfo) {
        guard state.labMode == nil else { return }
        switch session.state {
        case .waitingPermission:
            showPeek(.agent(session), duration: nil)
        case .done:
            showPeek(.agent(session), duration: 5)
        default:
            if case .agent(let shown) = state.peek, shown.id == session.id { state.peek = nil }
        }
    }

    /// `duration` nil keeps the peek until something replaces or clears it.
    private func showPeek(_ kind: PeekKind, duration: TimeInterval? = 3.0) {
        guard !state.isExpanded, Date() >= peeksEnabledAfter else { return }
        state.showPeek(kind, duration: duration)
    }

    @ViewBuilder
    private var peekView: some View {
        Group {
            if case .agent(let session) = state.peek {
                AgentPeek(session: session)
            } else {
                PeekNowPlaying(text: nowPlayingPeekText)
                    // Reset alignment/scroll when the track changes mid-peek.
                    .id(nowPlayingPeekText)
            }
        }
        .padding(.horizontal, Layout.shapeInset + 10)
    }

    private var nowPlayingPeekText: String {
        if state.labMode != nil { return "Midnight City — M83" }
        return nowPlaying.artist.isEmpty
            ? nowPlaying.title
            : "\(nowPlaying.title) — \(nowPlaying.artist)"
    }

    private var resolvedSelectedTabID: String {
        if state.selectedTabID == "claudeCode" && !ccEnabled { return "home" }
        if state.selectedTabID == "tray" && !trayEnabled { return "home" }
        return state.selectedTabID
    }

    private func syncModuleRuntimes() {
        if ccEnabled {
            ccController.activate()
        } else {
            ccController.deactivate()
            if case .agent = state.peek { state.peek = nil }
        }
        if trayEnabled { trayController.activate() } else { trayController.deactivate() }
    }

    private var earsLayer: some View {
        HStack(spacing: 0) {
            AlbumArtView(image: nowPlaying.artwork)
                .frame(width: artSize, height: artSize)
                .padding(.leading, artLeadingPad)

            Spacer(minLength: 0)

            rightEar
                .frame(width: earInteriorWidth, height: rightEarSize)
                .padding(.trailing, shapeSideInset + Layout.earInwardNudge)
        }
        // Pin to the collapsed width so the ears stay at their final position
        // while the shape is still shrinking — they fade in place, not slide in.
        .frame(width: collapsedWidth, height: notchHeight)
    }

    /// Session bars take the place of the music bars while sessions exist.
    @ViewBuilder
    private var rightEar: some View {
        let wave = MusicWaveView(isPlaying: nowPlaying.isPlaying)
            .frame(width: rightEarSize)
        if ccEnabled, let sessionState = ccController.sessionState {
            SessionBarsView(sessionState: sessionState) { wave }
        } else {
            wave
        }
    }

    private var expandedTopBar: some View {
        let flankWidth = max(0, (expandedWidth - notchWidth) / 2)
        let utilitySize = min(artSize, 20)
        return HStack(spacing: 0) {
            NotchTabBar(selected: $state.selectedTabID, appear: state.isExpanded)
                .padding(.leading, Layout.horizontalPadding)
                .padding(.trailing, Layout.notchTabClearance)
                .frame(width: flankWidth, alignment: .leading)
                .clipped()

            Color.clear.frame(width: notchWidth)

            HStack(spacing: 5) {
                Spacer(minLength: 0)
                if ccEnabled, let sessionState = ccController.sessionState {
                    SessionBarsView(sessionState: sessionState) { EmptyView() }
                        .frame(height: rightEarSize)
                        .popIn(state.isExpanded, order: 0)
                }
                WeatherBadge(weather: weather)
                    .popIn(state.isExpanded, order: 1)
                NotchMirrorButton(size: utilitySize, isActive: $state.isMirrorOpen)
                    .popIn(state.isExpanded, order: 2)
                #if DEBUG
                if bluetoothStore.proposal == .a || bluetoothStore.proposal == .b {
                    Button {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.8)) {
                            bluetoothStore.panelOpen.toggle()
                        }
                    } label: {
                        Image(systemName: "bluetooth")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: utilitySize, height: utilitySize)
                    }
                    .buttonStyle(NotchPressStyle())
                    .popIn(state.isExpanded, order: 3)
                }
                #endif
                NotchSettingsButton(size: utilitySize)
                    .popIn(state.isExpanded, order: 3)
            }
            .padding(.leading, Layout.notchTabClearance)
            .padding(.trailing, Layout.horizontalPadding)
            .frame(width: flankWidth, alignment: .trailing)
            .clipped()
        }
        .frame(height: notchHeight)
    }
}

// MARK: - Peek marquee

/// Now-playing peek content: music-note icon + track text. If the icon and text
/// fit within the available width, the pair is centered. If they overflow, the
/// icon pins to the leading edge and the text "blurs out" into the background at
/// the right, then slowly scrolls left until its end lands at the same trailing
/// padding as the leading icon padding, dissolving the fade as it arrives.
private struct PeekNowPlaying: View {
    let text: String
    @Environment(\.notchTiming) private var timing

    @State private var textWidth: CGFloat = 0
    @State private var iconWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    @State private var fadeOpacity: Double = 0
    @State private var started = false

    private let spacing: CGFloat = 6
    /// Width of the right-edge fade, in points.
    private let fade: CGFloat = 26

    var body: some View {
        GeometryReader { geo in
            let available = geo.size.width
            let textSpace = max(0, available - iconWidth - spacing)
            let overflow = max(0, textWidth - textSpace)
            let overflowing = overflow > 0.5

            HStack(spacing: spacing) {
                Image(systemName: "music.note")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .background(measure { iconWidth = $0 })

                textContent(textSpace: textSpace, height: geo.size.height, overflowing: overflowing)
            }
            .frame(width: available, alignment: overflowing ? .leading : .center)
            .onChange(of: overflow) { startScroll(overflow: $0) }
            .onAppear { startScroll(overflow: overflow) }
        }
        .frame(height: 16)
    }

    @ViewBuilder
    private func textContent(textSpace: CGFloat, height: CGFloat, overflowing: Bool) -> some View {
        let base = Text(text)
            .font(.system(size: Typography.primary, weight: .medium))
            .foregroundStyle(.white.opacity(0.9))
            .lineLimit(1)
            .fixedSize()
            .background(measure { textWidth = $0 })

        if overflowing {
            base
                .offset(x: offset)
                .frame(width: textSpace, height: height, alignment: .leading)
                .clipped()
                .overlay(alignment: .trailing) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                        .frame(width: fade)
                        .opacity(fadeOpacity)
                        .allowsHitTesting(false)
                }
        } else {
            base
        }
    }

    private func measure(_ assign: @escaping (CGFloat) -> Void) -> some View {
        GeometryReader { g in
            Color.clear
                .onAppear { assign(g.size.width) }
                .onChange(of: g.size.width) { assign($0) }
        }
    }

    private func startScroll(overflow: CGFloat) {
        guard !started, overflow > 0.5 else { return }
        started = true
        fadeOpacity = 1
        // Hold so the start is readable, then scroll exactly the overflow so the
        // end lands at matching trailing padding, dissolving the fade as it goes.
        // Budgeted to finish within the 3s peek: 0.5s hold + 2.0s scroll.
        withAnimation(timing.animation(.easeInOut(duration: 2.0), delay: 0.5)) {
            offset = -overflow
            fadeOpacity = 0
        }
    }
}
