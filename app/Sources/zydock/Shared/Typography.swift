import AppKit
import SwiftUI

enum Typography {
    static let primary: CGFloat = 12
    static let secondary: CGFloat = 10
    static let icon: CGFloat = 8
}

enum Layout {
    /// Shape's vertical sides are inset this far from the window edge (= NotchShape.topCornerRadius).
    static let shapeInset: CGFloat = 14
    /// Convex rounding on the bottom corners (collapsed).
    static let bottomCornerRadius: CGFloat = 12
    /// Convex rounding on the bottom corners (expanded).
    static let expandedBottomCornerRadius: CGFloat = 24
    /// Desired visual padding between the shape edge and content.
    static let contentPadding: CGFloat = 20
    /// Window-relative horizontal padding = shapeInset + contentPadding.
    static let horizontalPadding: CGFloat = shapeInset + contentPadding
    static let tabSegmentSpacing: CGFloat = 2
    static let tabSwitcherPadding: CGFloat = 3
    static let notchTabWidth: CGFloat = 30
    static let notchTabClearance: CGFloat = 6
    /// Small inward nudge applied to ear components so they don't sit too far outward.
    static let earInwardNudge: CGFloat = 1
    /// Height of the transient peek sliver below the collapsed notch.
    static let peekHeight: CGFloat = 30
    /// Extra width the collapsed notch springs out to on a track change or play/pause.
    static let skipBumpWidth: CGFloat = 24
    /// Expanded content area below the notch.
    static let expandedSize = CGSize(width: 550, height: 150)
    /// Expanded content area on the Tray tab: two rows of six cells.
    static let trayExpandedSize = CGSize(width: 640, height: 240)

    static func expandedWidth(for preferredWidth: CGFloat, notchWidth: CGFloat) -> CGFloat {
        let tabCount = CGFloat(ModuleRegistry.shared.all.count + 1)
        let switcherWidth = tabCount * notchTabWidth
            + (tabCount - 1) * tabSegmentSpacing + 2 * tabSwitcherPadding
        // Right flank holds: optional SessionBars (~30) + WeatherBadge (~44) +
        // Mirror (20) + Settings (20) + gaps (5pt each).
        let rightContentWidth: CGFloat = ModuleRegistry.shared.isEnabled("claudeCode") ? 129 : 95
        let leftFlank = horizontalPadding + switcherWidth + notchTabClearance
        let rightFlank = horizontalPadding + rightContentWidth + notchTabClearance
        let flankWidth = max(leftFlank, rightFlank)
        return max(preferredWidth, notchWidth + 2 * flankWidth)
    }
}

enum NotchBackground: String, CaseIterable, Identifiable {
    case black, liquidGlass

    static let key = "notchBackground"

    static var initial: Self {
        let defaults = UserDefaults.standard
        let legacyTint = defaults.string(forKey: "glassTint") ?? "black"
        if legacyTint == "black", let transparency = defaults.object(forKey: "panelTransparency") as? Double,
           transparency == 0 {
            return .black
        }
        return .liquidGlass
    }

    var id: Self { self }

    var label: String {
        switch self {
        case .black: "Black"
        case .liquidGlass: "Liquid Glass"
        }
    }
}

enum NotchGlassAppearance {
    static let tintRGBKey = "notchGlassTintRGB"
    static let defaultTintRGB = 0x000000
    static let tintOpacityKey = "notchGlassTintOpacity"
    static let defaultTintOpacity = 0.14
    static let notchShadeKey = "notchGlassCameraShade"
    static let defaultNotchShade = 0.35

    static func tintColor(for rgb: Int) -> Color {
        Color(.sRGB, red: Double((rgb >> 16) & 0xff) / 255,
              green: Double((rgb >> 8) & 0xff) / 255,
              blue: Double(rgb & 0xff) / 255)
    }

    static func tintRGB(for color: Color) -> Int? {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        let red = Int((rgb.redComponent * 255).rounded())
        let green = Int((rgb.greenComponent * 255).rounded())
        let blue = Int((rgb.blueComponent * 255).rounded())
        return (red << 16) | (green << 8) | blue
    }
}

// MARK: - Staggered pop-in

extension View {
    /// Bouncy, staggered entrance keyed on `visible`. Each sibling gets a
    /// different `order` so they spring in one after another rather than all
    /// fading together. Collapse is a quick fade with no bounce so content
    /// clears before the notch shape shrinks over it.
    func popIn(_ visible: Bool, order: Int = 0) -> some View {
        modifier(PopIn(visible: visible, order: order))
    }
}

private struct PopIn: ViewModifier {
    let visible: Bool
    let order: Int
    @Environment(\.notchTiming) private var timing

    func body(content: Content) -> some View {
        content
            .scaleEffect(visible ? 1 : 0.5, anchor: .center)
            .opacity(visible ? 1 : 0)
            .blur(radius: visible ? 0 : 12)
            .animation(animation, value: visible)
    }

    private var animation: Animation {
        // This damping peaks at 1.02 when springing from 0.5 to 1.0 at rest.
        visible
            ? timing.animation(.spring(response: 0.36, dampingFraction: 0.715646),
                               delay: 0.06 + Double(order) * timing.contentStagger)
            : timing.animation(.easeIn(duration: 0.12))
    }
}
