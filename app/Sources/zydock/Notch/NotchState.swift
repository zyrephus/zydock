import SwiftUI

enum PeekKind: Equatable {
    case nowPlaying
    case agent(SessionInfo)
}

final class NotchState: ObservableObject {
    @Published var isExpanded: Bool = false
    @Published var selectedTabID: String = "home"
    /// Transient event surfaced as a small sliver under the collapsed notch.
    @Published var peek: PeekKind?
    /// A drag is over the notch and the Tray module can take it.
    @Published var isTrayDropTargeted = false
    /// A file drag is in progress near the notch.
    @Published var isFileDragging = false
    /// On-demand Quick Mirror overlay; always resets to false on collapse.
    @Published var isMirrorOpen = false

    func expandedSize(notchWidth: CGFloat) -> CGSize {
        let preferred = selectedTabID == "tray" && ModuleRegistry.shared.isEnabled("tray")
            ? Layout.trayExpandedSize
            : Layout.expandedSize
        return CGSize(width: Layout.expandedWidth(for: preferred.width, notchWidth: notchWidth), height: preferred.height)
    }
}
