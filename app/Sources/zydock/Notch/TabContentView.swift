import SwiftUI

struct TabContentView: View {
    var selectedTabID: String
    var isExpanded: Bool
    @Binding var isMirrorOpen: Bool
    @ObservedObject var nowPlaying: NowPlayingManager
    @ObservedObject var metrics: MetricsPoller
    @ObservedObject var calendar: CalendarManager
    var sessionState: SessionState?
    var trayManager: TrayManager?
    var isTrayDropTargeted: Bool
    var shareViaAirDrop: ([URL]) -> Void
    @Environment(\.notchTiming) private var timing

    var body: some View {
        ZStack {
            if isMirrorOpen {
                MirrorView(isOpen: $isMirrorOpen)
                    .transition(transition)
            } else {
                switch selectedTabID {
                case "home":
                    HomeView(nowPlaying: nowPlaying, metrics: metrics, calendar: calendar, isExpanded: isExpanded)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("notch.content.home")
                        .transition(transition)
                case "claudeCode":
                    if let sessionState {
                        ClaudeCodeView(sessionState: sessionState)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("notch.content.claudeCode")
                            .popIn(isExpanded)
                            .transition(transition)
                    } else {
                        HomeView(nowPlaying: nowPlaying, metrics: metrics, calendar: calendar, isExpanded: isExpanded)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("notch.content.home")
                            .transition(transition)
                    }
                case "tray":
                    if let trayManager {
                        TrayView(trayManager: trayManager, isDropTargeted: isTrayDropTargeted, shareViaAirDrop: shareViaAirDrop)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("notch.content.tray")
                            .popIn(isExpanded)
                            .transition(transition)
                    } else {
                        HomeView(nowPlaying: nowPlaying, metrics: metrics, calendar: calendar, isExpanded: isExpanded)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("notch.content.home")
                            .transition(transition)
                    }
                case "system":
                    SystemView(metrics: metrics, isExpanded: isExpanded)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("notch.content.system")
                        .popIn(isExpanded)
                        .transition(transition)
                default:
                    HomeView(nowPlaying: nowPlaying, metrics: metrics, calendar: calendar, isExpanded: isExpanded)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("notch.content.home")
                        .transition(transition)
                }
            }
        }
        .animation(timing.animation(.spring(response: 0.34, dampingFraction: 0.82)), value: selectedTabID)
        .animation(timing.animation(.spring(response: 0.32, dampingFraction: 0.82)), value: isMirrorOpen)
    }

    private var transition: AnyTransition {
        .opacity.combined(with: .scale(scale: 0.98))
    }
}

// MARK: - Home

struct HomeView: View {
    @ObservedObject var nowPlaying: NowPlayingManager
    @ObservedObject var metrics: MetricsPoller
    @ObservedObject var calendar: CalendarManager
    var isExpanded: Bool

    var body: some View {
        GeometryReader { geo in
            let available = geo.size.width - Layout.horizontalPadding * 2 - 1
            let rowHeight = geo.size.height - 8 - 20
            HStack(alignment: .top, spacing: 0) {
                MusicSection(nowPlaying: nowPlaying, isExpanded: isExpanded)
                    .frame(width: available * 3 / 5)
                Rectangle()
                    .fill(Color.white.opacity(0.1))
                    .frame(width: 1)
                    .padding(.vertical, 6)
                    .popIn(isExpanded, order: 2)
                CalendarSection(calendar: calendar, isExpanded: isExpanded)
                    // Fixed height so a full event list can't stretch the row and
                    // push the music controls down.
                    .frame(width: available * 2 / 5, height: rowHeight, alignment: .top)
                    .padding(.leading, 10)
                    .padding(.trailing, 4)
                    .popIn(isExpanded, order: 3)
            }
            .padding(.horizontal, Layout.horizontalPadding)
            .padding(.top, 8)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

// MARK: - Music

private struct MusicSection: View {
    @ObservedObject var nowPlaying: NowPlayingManager
    var isExpanded: Bool

    var body: some View {
        GeometryReader { geo in
            let textMinWidth: CGFloat = 140
            let spacing: CGFloat = 10
            let trailing: CGFloat = 10
            let widthBudget = max(0, geo.size.width - textMinWidth - spacing - trailing)
            let artSize = max(0, min(geo.size.height, widthBudget))
            HStack(alignment: .top, spacing: 10) {
                Button(action: { nowPlaying.openActiveApp() }) {
                    AlbumArtView(image: nowPlaying.artwork, cornerRadius: Layout.bottomCornerRadius)
                        .frame(width: artSize, height: artSize)
                        .background(alignment: .center) {
                            backlight(size: artSize)
                        }
                }
                .buttonStyle(NotchPressStyle())
                .disabled(!nowPlaying.hasMedia)
                .popIn(isExpanded, order: 0)

                VStack(alignment: .leading, spacing: 4) {
                    titleBlock
                    Spacer(minLength: 2)
                    let players = nowPlaying.playersToConnect
                    if players.isEmpty {
                        controlsRow
                            .disabled(!nowPlaying.hasMedia)
                    } else {
                        connectControl(players)
                            .disabled(nowPlaying.isConnecting)
                    }
                    if nowPlaying.hasMedia {
                        progressBlock
                            .disabled(!players.isEmpty)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .popIn(isExpanded, order: 1)
            }
        }
        .padding(.trailing, 10)
        .onChange(of: isExpanded, initial: true) { _, expanded in
            if expanded { nowPlaying.refreshPlayers() }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(nowPlaying.hasMedia ? nowPlaying.title : "Nothing Playing")
                .font(.system(size: Typography.primary, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
            if nowPlaying.hasMedia, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: Typography.secondary))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2)
            }
        }
    }

    private var controlsRow: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            mediaButton("backward.fill") { nowPlaying.previousTrack() }
            Spacer(minLength: 8)
            mediaButton(nowPlaying.isPlaying ? "pause.fill" : "play.fill") { nowPlaying.togglePlayPause() }
            Spacer(minLength: 8)
            mediaButton("forward.fill") { nowPlaying.nextTrack() }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func connectControl(_ players: [NowPlayingManager.Source]) -> some View {
        if players.count == 1, let player = players.first {
            Button("Connect \(player.rawValue)") { nowPlaying.connect(player) }
                .buttonStyle(ZydockActionButtonStyle(prominent: true))
        } else {
            Menu("Connect Player") {
                ForEach(players) { player in
                    Button(player.rawValue) { nowPlaying.connect(player) }
                }
            }
        }
    }

    private var progressBlock: some View {
        VStack(spacing: 2) {
            Slider(
                value: Binding(
                    get: { nowPlaying.duration > 0 ? nowPlaying.elapsedTime / nowPlaying.duration : 0 },
                    set: { nowPlaying.scrub(fraction: $0) }
                ),
                onEditingChanged: { editing in
                    if !editing, nowPlaying.duration > 0 {
                        nowPlaying.seek(fraction: nowPlaying.elapsedTime / nowPlaying.duration)
                    }
                }
            )
            .controlSize(.mini)
            .tint(.white)
            .environment(\.controlActiveState, .key)
            .frame(height: 14)
            .accessibilityLabel("Playback position")

            HStack {
                Text(formatTime(nowPlaying.elapsedTime))
                Spacer()
                Text(nowPlaying.duration > 0
                     ? "-\(formatTime(max(0, nowPlaying.duration - nowPlaying.elapsedTime)))"
                     : "–")
            }
            .font(.system(size: Typography.secondary, design: .monospaced))
            .foregroundStyle(.white.opacity(0.4))
        }
    }

    private var subtitle: String {
        [nowPlaying.artist, nowPlaying.album]
            .filter { !$0.isEmpty }
            .joined(separator: " — ")
    }

    @ViewBuilder
    private func backlight(size: CGFloat) -> some View {
        if let image = nowPlaying.artwork {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: size * 1.2, height: size * 1.2)
                .blur(radius: 28)
                .opacity(0.4)
                .allowsHitTesting(false)
        }
    }

    private func mediaButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 28)
        }
        .buttonStyle(NotchPressStyle())
    }

    private func formatTime(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
