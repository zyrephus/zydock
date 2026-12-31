import SwiftUI

struct GlassTabSwitcher<Option: Hashable, Label: View>: View {
    let title: String
    let options: [Option]
    @Binding var selection: Option
    var segmentWidth: CGFloat? = nil
    var itemIdentifier: ((Option) -> String)? = nil
    @ViewBuilder var label: (Option) -> Label

    @Namespace private var indicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.notchTiming) private var timing

    var body: some View {
        Group {
            if reduceTransparency {
                segments.background(Color(white: 0.18), in: Capsule())
            } else {
                segments.glassEffect(.regular.interactive(), in: .capsule)
                    .overlay {
                        // Keep the glass edge visible against the black notch.
                        Capsule()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [.white.opacity(0.24), .white.opacity(0.04), .white.opacity(0.12)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.5
                            )
                            .allowsHitTesting(false)
                    }
            }
        }
        .animation(reduceMotion ? nil : timing.animation(.spring(response: 0.32, dampingFraction: 0.78)), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private var segments: some View {
        HStack(spacing: Layout.tabSegmentSpacing) {
            ForEach(options, id: \.self) { option in
                Button {
                    selection = option
                } label: {
                    label(option)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(selection == option ? 1 : 0.75))
                        .padding(.horizontal, segmentWidth == nil ? 9 : 0)
                        .frame(width: segmentWidth)
                        .frame(minWidth: 26, minHeight: 24)
                        .background {
                            if selection == option {
                                Capsule()
                                    .fill(.white.opacity(reduceTransparency ? 0.28 : 0.20))
                                    .matchedGeometryEffect(id: "selection", in: indicator)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(NotchPressStyle())
                .accessibilityIdentifier(itemIdentifier?(option) ?? "")
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
        .padding(Layout.tabSwitcherPadding)
        .fixedSize()
    }
}

struct NotchTabBar: View {
    @Binding var selected: String
    var appear: Bool = true
    @ObservedObject var registry: ModuleRegistry = .shared
    @Environment(\.notchTiming) private var timing
    #if DEBUG
    @ObservedObject private var bluetooth = BluetoothProposalStore.shared
    #endif

    /// The panel changes size with the tab, so the change runs in a spring.
    private var animatedSelection: Binding<String> {
        Binding(
            get: { selected },
            set: { id in
                withAnimation(timing.animation(.spring(response: 0.32, dampingFraction: 0.78))) { selected = id }
            }
        )
    }

    var body: some View {
        #if DEBUG
        HStack(spacing: Layout.tabSegmentSpacing) {
            GlassTabSwitcher(
                title: "Tab", options: registry.tabs.map(\.id), selection: animatedSelection,
                segmentWidth: Layout.notchTabWidth,
                itemIdentifier: { "notch.tab.\($0)" }
            ) { id in
                if let tab = registry.tabs.first(where: { $0.id == id }) {
                    Image(systemName: tab.icon)
                        .accessibilityLabel(tab.title)
                }
            }
            .accessibilityIdentifier("notch.tabBar")
            if bluetooth.proposal == .b {
                Button {
                    bluetooth.panelOpen.toggle()
                } label: {
                    Image(systemName: "bluetooth")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .frame(width: Layout.notchTabWidth)
                        .frame(minHeight: 24)
                        .contentShape(Capsule())
                }
                .buttonStyle(NotchPressStyle())
                .accessibilityLabel("Bluetooth proposal tab")
            }
        }
        .popIn(appear)
        #else
        GlassTabSwitcher(
            title: "Tab", options: registry.tabs.map(\.id), selection: animatedSelection,
            segmentWidth: Layout.notchTabWidth,
            itemIdentifier: { "notch.tab.\($0)" }
        ) { id in
            if let tab = registry.tabs.first(where: { $0.id == id }) {
                Image(systemName: tab.icon)
                    .accessibilityLabel(tab.title)
            }
        }
        .accessibilityIdentifier("notch.tabBar")
        .popIn(appear)
        #endif
    }
}

struct NotchPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .opacity(configuration.isPressed ? 0.8 : 1.0)
            .animation(.spring(response: 0.2, dampingFraction: 0.7),
                       value: configuration.isPressed)
    }
}
