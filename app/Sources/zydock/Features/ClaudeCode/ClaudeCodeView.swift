import SwiftUI

struct ClaudeCodeView: View {
    @ObservedObject var sessionState: SessionState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header

            if !sessionState.isConnected {
                statusRow(color: .gray, text: "daemon offline")
                    .transition(.opacity)
            } else if sessionState.activeSessions.isEmpty {
                HStack(spacing: 8) {
                    SessionBar(state: .idle)
                        .frame(height: 12)
                    Text("no active sessions")
                        .font(.system(size: Typography.primary, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .padding(.horizontal, 6)
                .transition(.opacity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(sessionState.activeSessions) { session in
                            sessionRow(session)
                                .transition(.opacity)
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, Layout.horizontalPadding)
        .padding(.top, 2)
        .padding(.bottom, Layout.contentPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeInOut(duration: 0.25), value: sessionState.activeSessions.map(\.id))
    }

    private var header: some View {
        HStack {
            Text("Agents")
                .font(.system(size: Typography.primary, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.5))

            Spacer()

            let count = sessionState.activeSessions.count
            Text("\(count) active")
                .font(.system(size: Typography.primary, design: .monospaced))
                .foregroundStyle(.white.opacity(0.5))
        }
    }

    private func statusRow(color: Color, text: String) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(text)
                .font(.system(size: Typography.primary, design: .monospaced))
                .foregroundStyle(.white.opacity(0.6))
        }
    }

    private func sessionRow(_ session: SessionInfo) -> some View {
        HStack(spacing: 8) {
            SessionBar(state: session.state)
                .frame(height: 12)

            AgentIcon(agent: session.agent, size: 13)
                .foregroundStyle(.white.opacity(0.85))
                .help(session.agent.displayName)

            Text(session.project)
                .font(.system(size: Typography.primary, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.middle)

            Text(session.activity)
                .font(.system(size: Typography.primary, design: .monospaced))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.2), value: session.state)

            Spacer(minLength: 8)

            Text(session.since, style: .timer)
                .font(.system(size: Typography.primary, design: .monospaced))
                .foregroundStyle(.white.opacity(0.5))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(DockState.waitingPermission.color.opacity(session.state == .waitingPermission ? 0.16 : 0))
        )
        .accessibilityElement(children: .combine)
    }
}
