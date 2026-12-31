import SwiftUI

enum PeekKind: Equatable {
    case nowPlaying
    case agent(SessionInfo)
}

final class NotchState: ObservableObject {
    @Published var isExpanded: Bool = false
    // Keep the glass visible through the close animation until the frame settles.
    @Published var showsGlassBackdrop = false
    @Published var selectedTabID: String = "home"
    /// Transient event surfaced as a small sliver under the collapsed notch.
    @Published var peek: PeekKind?
    /// A drag is over the notch and the Tray module can take it.
    @Published var isTrayDropTargeted = false
    /// A file drag is in progress near the notch.
    @Published var isFileDragging = false
    /// On-demand Quick Mirror overlay; always resets to false on collapse.
    @Published var isMirrorOpen = false
    /// Bumped to cancel in-flight collapse animations and snap directly to
    /// the settled state (e.g. when switching spaces mid-shrink).
    @Published var snapID: Int = 0
    @Published var timing = NotchTiming()
    @Published var skipBump: CGFloat = 0

    #if DEBUG
    @Published var labBluetoothVisible = false
    @Published var labBluetoothProposal: BluetoothProposal = .a
    @Published var labBluetoothPeekVisible = false
    #endif

    enum LabMode {
        case scripted, mouse
    }

    @Published var labMode: LabMode?
    var acknowledgesCollapse = true

    private var bumpReturn: DispatchWorkItem?
    private var peekDismissal: DispatchWorkItem?

    func playSkipBump() {
        bumpReturn?.cancel()
        withAnimation(timing.animation(.spring(response: 0.18, dampingFraction: 0.6))) {
            skipBump = Layout.skipBumpWidth
        }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(self.timing.animation(.spring(response: 0.3, dampingFraction: 0.55))) {
                self.skipBump = 0
            }
            self.bumpReturn = nil
        }
        bumpReturn = item
        DispatchQueue.main.asyncAfter(deadline: .now() + timing.time(0.15), execute: item)
    }

    func showPeek(_ kind: PeekKind, duration: TimeInterval?) {
        peekDismissal?.cancel()
        peekDismissal = nil
        peek = kind
        guard let duration else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.peek == kind else { return }
            self.peek = nil
            self.peekDismissal = nil
        }
        peekDismissal = item
        DispatchQueue.main.asyncAfter(deadline: .now() + timing.time(duration), execute: item)
    }

    func clearTransientAnimations() {
        bumpReturn?.cancel()
        bumpReturn = nil
        peekDismissal?.cancel()
        peekDismissal = nil
        skipBump = 0
        peek = nil
    }

    func expandedSize(notchWidth: CGFloat) -> CGSize {
        #if DEBUG
        if labBluetoothVisible {
            switch labBluetoothProposal {
            case .a: return CGSize(width: 600, height: 210)
            case .b: return CGSize(width: 550, height: 170)
            case .c: return CGSize(width: 470, height: 160)
            }
        }
        #endif
        let preferred = selectedTabID == "tray" && ModuleRegistry.shared.isEnabled("tray")
            ? Layout.trayExpandedSize
            : Layout.expandedSize
        return CGSize(width: Layout.expandedWidth(for: preferred.width, notchWidth: notchWidth), height: preferred.height)
    }
}
