import SwiftUI

struct NotchView: View {
    var notchHeight: CGFloat
    var notchWidth: CGFloat
    var earWidth: CGFloat
    @ObservedObject var state: NotchState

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

    @AppStorage(Layout.panelTransparencyKey) private var panelTransparency = 0.3
    @AppStorage(GlassTint.key) private var glassTint = GlassTint.black.rawValue
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var timing: NotchTiming { state.timing }
    private var collapsedWidth: CGFloat { notchWidth + earWidth * 2 + state.skipBump }
    private var isPeeking: Bool { state.peek != nil && !state.isExpanded }
    private var shapeWidth: CGFloat { state.isExpanded ? expandedWidth : collapsedWidth }
    private var shapeHeight: CGFloat {
        if state.isExpanded { return notchHeight + expandedHeight }
        return isPeeking ? notchHeight + Layout.peekHeight : notchHeight
    }

    /// The shape leads the whole sequence with a deliberate spring; a touch
    /// stiffer on the way out so the notch settles shut. Once it's open, the
    /// individual components spring in (see popIn).
    private var shapeAnimation: Animation {
        state.isExpanded
            ? timing.animation(.spring(response: timing.openResponse, dampingFraction: 0.84))
            : timing.animation(.spring(response: timing.closeResponse, dampingFraction: 0.92))
    }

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
            .animation(shapeAnimation, value: state.isExpanded)
            .animation(timing.animation(.spring(response: 0.38, dampingFraction: 0.78)), value: isPeeking)
            .id(state.snapID)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(state.labMode != .scripted)
            // The notch is dark in both system appearances, so glass and
            // semantic colors resolve for dark.
            .environment(\.colorScheme, .dark)
            .environment(\.notchTiming, timing)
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

    /// Black over the hardware notch, fading into a clear glass panel below
    /// it. The transparency setting thins the tint layer up to its midpoint
    /// and fades the glass out above it. Solid black with Reduce Transparency.
    @ViewBuilder
    private var notchBackground: some View {
        let shape = NotchShape(bottomCornerRadius: state.isExpanded ? Layout.expandedBottomCornerRadius : Layout.bottomCornerRadius)
        if reduceTransparency {
            shape.fill(Color.black)
        } else {
            let tint = (GlassTint(rawValue: glassTint) ?? .black).color
            Color.clear
                .glassEffect(.clear, in: shape)
                .opacity(min(1, 2 - 2 * panelTransparency))
                .overlay(tint.opacity(max(0, 1 - 2 * panelTransparency)))
                .overlay(alignment: .top) {
                    VStack(spacing: 0) {
                        Color.black.frame(height: notchHeight)
                        LinearGradient(gradient: Self.glassFade, startPoint: .top, endPoint: .bottom)
                            .frame(height: Layout.glassFadeHeight)
                    }
                }
                .clipShape(shape)
        }
    }

    /// Black to clear on a smootherstep curve. Its slope is zero at both
    /// ends, so neither the black edge nor the glass edge shows a line.
    private static let glassFade = Gradient(stops: (0...16).map { i in
        let t = Double(i) / 16
        let eased = t * t * t * (t * (t * 6 - 15) + 10)
        return .init(color: .black.opacity(1 - eased), location: t)
    })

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
        if ccEnabled { ccController.activate() } else { ccController.deactivate() }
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
