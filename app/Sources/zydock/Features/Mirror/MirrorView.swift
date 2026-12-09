import SwiftUI

/// Top-right notch toggle button for the on-demand Quick Mirror.
struct NotchMirrorButton: View {
    var size: CGFloat
    @Binding var isActive: Bool
    @State private var hovering = false

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
                isActive.toggle()
            }
        } label: {
            Image(systemName: "camera.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(isActive ? 0.98 : (hovering ? 0.95 : 0.7)))
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(Color.white.opacity(isActive ? 0.18 : (hovering ? 0.08 : 0)))
                )
                .contentShape(Circle())
        }
        .buttonStyle(NotchPressStyle())
        .help(isActive ? "Close Mirror" : "Quick Mirror")
        .accessibilityLabel(isActive ? "Close Quick Mirror" : "Open Quick Mirror")
        .onHover { entering in
            withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                hovering = entering
            }
        }
    }
}

/// Centered live mirror preview right below the physical MacBook camera.
struct MirrorView: View {
    @Binding var isOpen: Bool
    @StateObject private var camera = CameraMirrorManager()

    var body: some View {
        GeometryReader { geo in
            let maxH = max(0, geo.size.height - 4 - Layout.contentPadding)
            let previewWidth = min(max(0, geo.size.width - Layout.horizontalPadding * 2), maxH * 2.2)

            ZStack {
                switch camera.authorization {
                case .authorized:
                    if camera.noCamera {
                        statusMessage(icon: "video.slash", text: "No camera available")
                    } else {
                        mirrorFrame(width: previewWidth, height: maxH)
                    }
                case .notDetermined:
                    requestAccessView
                case .denied:
                    deniedAccessView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, Layout.horizontalPadding)
            .padding(.top, 4)
            .padding(.bottom, Layout.contentPadding)
        }
        .onAppear { camera.start() }
        .onDisappear { camera.stop() }
    }

    private func mirrorFrame(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14)
                .fill(Color.white.opacity(0.06))

            if !camera.isRunning {
                Image(systemName: "camera.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white.opacity(0.25))
            }

            CameraPreviewView(session: camera.session)
                // Flip horizontally so it behaves like a real mirror.
                .scaleEffect(x: -1, y: 1)
                .opacity(camera.isRunning ? 1 : 0)
                .animation(.easeOut(duration: 0.2), value: camera.isRunning)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
        )
        .onTapGesture {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
                isOpen = false
            }
        }
        .help("Click to close mirror")
    }

    private var requestAccessView: some View {
        VStack(spacing: 6) {
            Image(systemName: "camera.fill")
                .font(.system(size: 16))
                .foregroundStyle(.white.opacity(0.35))
            Button(action: { camera.start() }) {
                Text("Allow Camera Access")
                    .font(.system(size: Typography.secondary, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(NotchPressStyle())
        }
    }

    private var deniedAccessView: some View {
        VStack(spacing: 4) {
            Text("Camera access denied")
                .font(.system(size: Typography.secondary))
                .foregroundStyle(.white.opacity(0.45))
            Button(action: { camera.openSystemSettings() }) {
                Text("Open Settings")
                    .font(.system(size: Typography.secondary, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .underline()
            }
            .buttonStyle(.plain)
        }
    }

    private func statusMessage(icon: String, text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundStyle(.white.opacity(0.3))
            Text(text)
                .font(.system(size: Typography.secondary))
                .foregroundStyle(.white.opacity(0.45))
        }
    }
}
