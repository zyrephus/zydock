import SwiftUI

/// Notch silhouette: flat top edge flush with the screen, concave arcs at the
/// top corners that flare outward (mimicking the hardware notch), and convex
/// rounded corners at the bottom.
struct NotchShape: Shape, Animatable {
    var topCornerRadius: CGFloat = Layout.shapeInset
    var bottomCornerRadius: CGFloat = Layout.bottomCornerRadius
    var topExtension: CGFloat = 0

    var animatableData: CGFloat {
        get { bottomCornerRadius }
        set { bottomCornerRadius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let tr = topCornerRadius
        let br = bottomCornerRadius
        let w = rect.width
        let h = rect.height
        let top = topExtension

        p.move(to: CGPoint(x: 0, y: 0))
        p.addLine(to: CGPoint(x: 0, y: top))
        p.addQuadCurve(
            to: CGPoint(x: tr, y: top + tr),
            control: CGPoint(x: tr, y: top)
        )
        p.addLine(to: CGPoint(x: tr, y: h - br))
        p.addQuadCurve(
            to: CGPoint(x: tr + br, y: h),
            control: CGPoint(x: tr, y: h)
        )
        p.addLine(to: CGPoint(x: w - tr - br, y: h))
        p.addQuadCurve(
            to: CGPoint(x: w - tr, y: h - br),
            control: CGPoint(x: w - tr, y: h)
        )
        p.addLine(to: CGPoint(x: w - tr, y: top + tr))
        p.addQuadCurve(
            to: CGPoint(x: w, y: top),
            control: CGPoint(x: w - tr, y: top)
        )
        p.addLine(to: CGPoint(x: w, y: 0))
        p.closeSubpath()
        return p
    }
}

/// Shared by the controls and the window that renders their backdrop.
struct NotchGeometry {
    var height: CGFloat
    var width: CGFloat
    var earWidth: CGFloat
    var state: NotchState

    var isPeeking: Bool { state.peek != nil && !state.isExpanded }
    var collapsedWidth: CGFloat { width + earWidth * 2 + state.skipBump }

    var size: CGSize {
        if state.isExpanded {
            let expanded = state.expandedSize(notchWidth: width)
            return CGSize(width: expanded.width, height: height + expanded.height)
        }
        return CGSize(width: collapsedWidth, height: height + (isPeeking ? Layout.peekHeight : 0))
    }

    var shape: NotchShape {
        NotchShape(bottomCornerRadius: state.isExpanded ? Layout.expandedBottomCornerRadius : Layout.bottomCornerRadius)
    }

    var expansionAnimation: Animation {
        let timing = state.timing
        return state.isExpanded
            ? timing.animation(.spring(response: timing.openResponse, dampingFraction: 0.84))
            : timing.animation(.spring(response: timing.closeResponse, dampingFraction: 0.92))
    }

    var peekAnimation: Animation {
        state.timing.animation(.spring(response: 0.38, dampingFraction: 0.78))
    }
}

struct NotchGlassBackdrop: View {
    var notchHeight: CGFloat
    var notchWidth: CGFloat
    var earWidth: CGFloat
    @ObservedObject var state: NotchState

    @ObservedObject private var registry: ModuleRegistry = .shared

    var body: some View {
        let geometry = NotchGeometry(height: notchHeight, width: notchWidth, earWidth: earWidth, state: state)
        let overhang: CGFloat = 16
        var lensShape = geometry.shape
        lensShape.topExtension = overhang
        return Color.clear
            // Put the lens's bright top edge above the visible outline.
            .glassEffect(.clear, in: lensShape)
            .padding(.top, -overhang)
            .clipShape(geometry.shape)
            .frame(width: geometry.size.width, height: geometry.size.height)
            .animation(geometry.expansionAnimation, value: state.isExpanded)
            .animation(geometry.peekAnimation, value: geometry.isPeeking)
            .id(state.snapID)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.colorScheme, .dark)
    }
}
