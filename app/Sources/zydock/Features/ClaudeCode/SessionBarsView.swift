import SwiftUI

extension DockState {
    /// Okabe-Ito based palette, so the states stay distinct with a color
    /// vision deficiency.
    var color: Color {
        switch self {
        case .thinking:          return Color(red: 0.337, green: 0.706, blue: 0.914)
        case .toolActive:        return Color(red: 0.800, green: 0.475, blue: 0.655)
        case .waitingPermission: return Color(red: 0.902, green: 0.624, blue: 0.000)
        case .done:              return Color(red: 0.184, green: 0.812, blue: 0.608)
        case .idle, .disconnected: return Color(red: 0.541, green: 0.561, blue: 0.612)
        }
    }

    /// Seconds for one fade of the glow. Still states have none. Needs-you
    /// runs at double speed, so color is not its only cue.
    var glowPeriod: Double? {
        switch self {
        case .thinking, .toolActive: return 0.9
        case .waitingPermission:     return 0.45
        default:                     return nil
        }
    }
}

/// One session as a fixed-size capsule colored by its state.
struct SessionBar: View {
    let state: DockState

    var body: some View {
        // A new identity per state restarts the glow at the new speed.
        GlowCapsule(state: state).id(state)
    }
}

private struct GlowCapsule: View {
    let state: DockState
    @State private var dim = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule()
            .fill(state.color)
            .frame(width: 2)
            .shadow(color: state.color.opacity(state.glowPeriod == nil ? 0 : 0.9), radius: 3)
            .opacity(opacity)
            .onAppear {
                guard let period = state.glowPeriod, !reduceMotion else { return }
                withAnimation(.easeInOut(duration: period).repeatForever(autoreverses: true)) {
                    dim = true
                }
            }
    }

    private var opacity: Double {
        if state == .idle { return 0.35 }
        return dim ? 0.45 : 1
    }
}

/// One bar per session, in arrival order. Shows `fallback` with no sessions.
struct SessionBarsView<Fallback: View>: View {
    @ObservedObject var sessionState: SessionState
    @ViewBuilder var fallback: Fallback

    private let cap = 6

    var body: some View {
        let sessions = sessionState.activeSessions
        if sessions.isEmpty {
            fallback
        } else {
            // Past the cap, four bars leave room for the count.
            let shown = sessions.count > cap ? 4 : sessions.count
            HStack(spacing: 3) {
                ForEach(sessions.prefix(shown)) { session in
                    SessionBar(state: session.state)
                }
                if sessions.count > shown {
                    Text("+\(sessions.count - shown)")
                        .font(.system(size: Typography.icon, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                        .fixedSize()
                }
            }
            .accessibilityElement()
            .accessibilityLabel("\(sessions.count) agent sessions")
        }
    }
}

/// Vector brand mark for an agent, compiled into Assets.car as a template SVG.
struct AgentIcon: View {
    let agent: AgentKind
    var size: CGFloat = 12

    var body: some View {
        Group {
            if let assetName = agent.assetName {
                Image(assetName)
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "terminal.fill")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(agent.displayName)
    }
}

/// Peek content for a session that needs input or finished.
struct AgentPeek: View {
    let session: SessionInfo

    var body: some View {
        HStack(spacing: 6) {
            SessionBar(state: session.state)
                .frame(height: 10)
            AgentIcon(agent: session.agent, size: 12)
                .foregroundStyle(.white.opacity(0.85))
            Text(session.project)
                .font(.system(size: Typography.primary, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
            Text(session.activity)
                .font(.system(size: Typography.primary))
                .foregroundStyle(.white.opacity(0.6))
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity)
    }
}
