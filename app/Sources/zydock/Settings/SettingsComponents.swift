import SwiftUI
import AppKit

/// Shared dark-mode visual language for the custom Settings and Onboarding windows.
enum ZydockChrome {
    static let windowBackground = Color(nsColor: NSColor(calibratedWhite: 0.085, alpha: 1))
    static let sidebarBackground = Color(nsColor: NSColor(calibratedWhite: 0.065, alpha: 1))
    static let cardBackground = Color.white.opacity(0.045)
    static let cardElevated = Color.white.opacity(0.075)
    static let border = Color.white.opacity(0.085)
    static let borderStrong = Color.white.opacity(0.18)
    static let primaryText = Color.white.opacity(0.94)
    static let secondaryText = Color.white.opacity(0.56)
    static let tertiaryText = Color.white.opacity(0.36)
    static let success = Color(red: 0.28, green: 0.82, blue: 0.48)
    static let warning = Color(red: 0.96, green: 0.68, blue: 0.24)
    static let danger = Color(red: 0.95, green: 0.36, blue: 0.36)
}

struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

struct SettingsCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(ZydockChrome.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(ZydockChrome.border, lineWidth: 1)
        )
    }
}

struct SettingsRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var icon: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ZydockChrome.primaryText.opacity(0.8))
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                    )
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ZydockChrome.primaryText)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(ZydockChrome.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 12)

            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

struct SettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(ZydockChrome.border)
            .frame(height: 1)
            .padding(.leading, 14)
    }
}

struct SettingsSectionHeader: View {
    let title: String
    var detail: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(ZydockChrome.tertiaryText)
            Spacer()
            if let detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(ZydockChrome.tertiaryText)
            }
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 6)
    }
}

struct StatusPill: View {
    enum Tone { case positive, warning, neutral }

    let text: String
    let tone: Tone

    private var dotColor: Color {
        switch tone {
        case .positive: return ZydockChrome.success
        case .warning: return ZydockChrome.warning
        case .neutral: return ZydockChrome.tertiaryText
        }
    }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(tone == .neutral ? ZydockChrome.secondaryText : ZydockChrome.primaryText.opacity(0.92))
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(
                Capsule()
                    .fill(dotColor.opacity(tone == .neutral ? 0.14 : 0.18))
            )
    }
}

struct ZydockActionButtonStyle: ButtonStyle {
    var prominent: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(prominent ? Color.black : ZydockChrome.primaryText)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        prominent
                            ? Color.white.opacity(configuration.isPressed ? 0.8 : 0.95)
                            : Color.white.opacity(configuration.isPressed ? 0.13 : 0.08)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(prominent ? Color.clear : ZydockChrome.border, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct AppIconView: View {
    var size: CGFloat

    var body: some View {
        if let icon = NSApp.applicationIconImage {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .fill(Color.white.opacity(0.1))
                .frame(width: size, height: size)
        }
    }
}

/// Crisp vector GitHub mark (24×24 viewBox normalized to the rect).
struct GitHubMark: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24.0
        let sy = rect.height / 24.0
        var p = Path()
        p.move(to: CGPoint(x: 12.0 * sx, y: 0.297 * sy))
        p.addCurve(to: CGPoint(x: 0.0 * sx, y: 12.297 * sy),
                   control1: CGPoint(x: 5.37 * sx, y: 0.297 * sy),
                   control2: CGPoint(x: 0.0 * sx, y: 5.67 * sy))
        p.addCurve(to: CGPoint(x: 8.205 * sx, y: 23.682 * sy),
                   control1: CGPoint(x: 0.0 * sx, y: 17.6 * sy),
                   control2: CGPoint(x: 3.438 * sx, y: 22.097 * sy))
        p.addCurve(to: CGPoint(x: 8.998 * sx, y: 23.105 * sy),
                   control1: CGPoint(x: 8.805 * sx, y: 23.795 * sy),
                   control2: CGPoint(x: 8.998 * sx, y: 23.425 * sy))
        p.addLine(to: CGPoint(x: 8.998 * sx, y: 20.871 * sy))
        p.addCurve(to: CGPoint(x: 4.965 * sx, y: 19.455 * sy),
                   control1: CGPoint(x: 5.66 * sx, y: 21.597 * sy),
                   control2: CGPoint(x: 4.965 * sx, y: 19.455 * sy))
        p.addCurve(to: CGPoint(x: 3.632 * sx, y: 17.699 * sy),
                   control1: CGPoint(x: 4.419 * sx, y: 18.068 * sy),
                   control2: CGPoint(x: 3.632 * sx, y: 17.699 * sy))
        p.addCurve(to: CGPoint(x: 3.715 * sx, y: 16.97 * sy),
                   control1: CGPoint(x: 2.543 * sx, y: 16.954 * sy),
                   control2: CGPoint(x: 3.715 * sx, y: 16.97 * sy))
        p.addCurve(to: CGPoint(x: 5.554 * sx, y: 18.207 * sy),
                   control1: CGPoint(x: 4.92 * sx, y: 17.054 * sy),
                   control2: CGPoint(x: 5.554 * sx, y: 18.207 * sy))
        p.addCurve(to: CGPoint(x: 9.046 * sx, y: 19.204 * sy),
                   control1: CGPoint(x: 6.624 * sx, y: 20.041 * sy),
                   control2: CGPoint(x: 8.361 * sx, y: 19.511 * sy))
        p.addCurve(to: CGPoint(x: 9.808 * sx, y: 17.6 * sy),
                   control1: CGPoint(x: 9.153 * sx, y: 18.429 * sy),
                   control2: CGPoint(x: 9.464 * sx, y: 17.899 * sy))
        p.addCurve(to: CGPoint(x: 4.341 * sx, y: 11.669 * sy),
                   control1: CGPoint(x: 7.143 * sx, y: 17.295 * sy),
                   control2: CGPoint(x: 4.341 * sx, y: 16.266 * sy))
        p.addCurve(to: CGPoint(x: 5.577 * sx, y: 8.448 * sy),
                   control1: CGPoint(x: 4.341 * sx, y: 10.358 * sy),
                   control2: CGPoint(x: 4.81 * sx, y: 9.288 * sy))
        p.addCurve(to: CGPoint(x: 5.694 * sx, y: 5.272 * sy),
                   control1: CGPoint(x: 5.453 * sx, y: 8.145 * sy),
                   control2: CGPoint(x: 5.042 * sx, y: 6.924 * sy))
        p.addCurve(to: CGPoint(x: 8.995 * sx, y: 6.502 * sy),
                   control1: CGPoint(x: 5.694 * sx, y: 5.272 * sy),
                   control2: CGPoint(x: 6.702 * sx, y: 4.95 * sy))
        p.addCurve(to: CGPoint(x: 11.998 * sx, y: 6.098 * sy),
                   control1: CGPoint(x: 9.952 * sx, y: 6.236 * sy),
                   control2: CGPoint(x: 10.978 * sx, y: 6.103 * sy))
        p.addCurve(to: CGPoint(x: 15.004 * sx, y: 6.502 * sy),
                   control1: CGPoint(x: 13.018 * sx, y: 6.103 * sy),
                   control2: CGPoint(x: 14.045 * sx, y: 6.236 * sy))
        p.addCurve(to: CGPoint(x: 18.301 * sx, y: 5.272 * sy),
                   control1: CGPoint(x: 17.295 * sx, y: 4.95 * sy),
                   control2: CGPoint(x: 18.301 * sx, y: 5.272 * sy))
        p.addCurve(to: CGPoint(x: 18.419 * sx, y: 8.448 * sy),
                   control1: CGPoint(x: 18.954 * sx, y: 6.925 * sy),
                   control2: CGPoint(x: 18.543 * sx, y: 8.146 * sy))
        p.addCurve(to: CGPoint(x: 19.654 * sx, y: 11.669 * sy),
                   control1: CGPoint(x: 19.189 * sx, y: 9.288 * sy),
                   control2: CGPoint(x: 19.654 * sx, y: 10.359 * sy))
        p.addCurve(to: CGPoint(x: 14.175 * sx, y: 17.59 * sy),
                   control1: CGPoint(x: 19.654 * sx, y: 16.278 * sy),
                   control2: CGPoint(x: 16.847 * sx, y: 17.293 * sy))
        p.addCurve(to: CGPoint(x: 14.998 * sx, y: 19.812 * sy),
                   control1: CGPoint(x: 14.605 * sx, y: 17.962 * sy),
                   control2: CGPoint(x: 14.998 * sx, y: 18.692 * sy))
        p.addLine(to: CGPoint(x: 14.998 * sx, y: 23.105 * sy))
        p.addCurve(to: CGPoint(x: 15.799 * sx, y: 23.681 * sy),
                   control1: CGPoint(x: 14.998 * sx, y: 23.424 * sy),
                   control2: CGPoint(x: 15.19 * sx, y: 23.799 * sy))
        p.addCurve(to: CGPoint(x: 24.0 * sx, y: 12.297 * sy),
                   control1: CGPoint(x: 20.564 * sx, y: 22.092 * sy),
                   control2: CGPoint(x: 24.0 * sx, y: 17.595 * sy))
        p.addCurve(to: CGPoint(x: 12.0 * sx, y: 0.297 * sy),
                   control1: CGPoint(x: 24.0 * sx, y: 5.67 * sy),
                   control2: CGPoint(x: 18.627 * sx, y: 0.297 * sy))
        p.closeSubpath()
        return p
    }
}
