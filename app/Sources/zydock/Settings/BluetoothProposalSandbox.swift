#if DEBUG
import AppKit
import RealityKit
import SwiftUI

enum BluetoothProposal: String, CaseIterable, Identifiable {
    case a = "Proposal A"
    case b = "Proposal B"
    case c = "Proposal C"
    var id: Self { self }
}

enum MockBluetoothDevice: String, CaseIterable, Identifiable {
    case sony = "Sony WH-1000XM5"
    case airpods = "AirPods Pro"
    case bose = "Bose SoundLink"
    var id: Self { self }
    var subtitle: String {
        switch self { case .sony: "Over-ear headphones"; case .airpods: "Earbuds + case"; case .bose: "Portable speaker" }
    }
    var icon: String { self == .airpods ? "airpodspro" : (self == .bose ? "speaker.wave.2.fill" : "headphones") }
}

@MainActor
final class BluetoothProposalStore: ObservableObject {
    static let shared = BluetoothProposalStore()
    @Published var proposal: BluetoothProposal = .a
    @Published var device: MockBluetoothDevice = .sony
    @Published var connected = false
    @Published var panelOpen = false
    @Published var peekVisible = false {
        didSet {
            if !peekVisible {
                dismissTask?.cancel()
                dismissTask = nil
                if peekHovering {
                    peekHovering = false
                }
            }
        }
    }
    @Published var peekHovering = false
    @Published var showBattery = true
    @Published var customModelURL: URL?
    @Published var generation = 0
    private var dismissTask: DispatchWorkItem?

    func connect() { connected = true; triggerPeek() }
    func disconnect() { connected = false; triggerPeek() }
    func dismissPeek() { peekVisible = false }
    func triggerPeek() {
        dismissTask?.cancel()
        dismissTask = nil
        peekVisible = true
        scheduleDismiss()
    }
    func scheduleDismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        guard peekVisible, !peekHovering else { return }
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.peekVisible, !self.peekHovering else { return }
            self.peekVisible = false
        }
        dismissTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: task)
    }
    func setPeekHovering(_ hovering: Bool) {
        guard peekVisible else {
            if peekHovering { peekHovering = false }
            return
        }
        peekHovering = hovering
        if hovering {
            dismissTask?.cancel()
            dismissTask = nil
        } else {
            scheduleDismiss()
        }
    }
}

private final class SubscriptionBox: @unchecked Sendable {
    var subscription: EventSubscription?

    func cancel() {
        subscription?.cancel()
        subscription = nil
    }

    deinit {
        subscription?.cancel()
    }
}

@MainActor
private final class BluetoothTurntableDriver: ObservableObject {
    private let subscriptionBox = SubscriptionBox()
    private var angle: Float = 0
    private var currentScale: Float = 0.72
    private var scaleVelocity: Float = 0
    private var targetScale: Float = 1.0
    private let angularSpeed: Float = (.pi * 2) / 8.0
    private(set) var isDisappeared = false

    func prepare(container: Entity, connected: Bool) {
        stop()
        isDisappeared = false
        angle = 0
        currentScale = 0.72
        scaleVelocity = 0
        targetScale = connected ? 1.0 : 0.72
        container.scale = SIMD3<Float>(repeating: currentScale)
    }

    func attach(_ subscription: EventSubscription) {
        subscriptionBox.cancel()
        subscriptionBox.subscription = subscription
    }

    func step(deltaTime: TimeInterval, container: Entity) {
        let dt = Float(min(max(deltaTime, 0), 1.0 / 20.0))
        angle = (angle + dt * angularSpeed).truncatingRemainder(dividingBy: .pi * 2)

        let stiffness: Float = targetScale >= 1.0 ? 150 : 120
        let damping: Float = targetScale >= 1.0 ? 14 : 20
        let accel = stiffness * (targetScale - currentScale) - damping * scaleVelocity
        scaleVelocity += accel * dt
        currentScale = max(0.1, currentScale + scaleVelocity * dt)

        container.transform.rotation = simd_quatf(angle: angle, axis: [0, 1, 0])
        container.scale = SIMD3<Float>(repeating: currentScale)
    }

    func setConnected(_ connected: Bool) {
        targetScale = connected ? 1.0 : 0.72
    }

    func markDisappeared() {
        isDisappeared = true
        stop()
    }

    func stop() {
        subscriptionBox.cancel()
    }
}

struct BluetoothDevice3DView: View {
    let device: MockBluetoothDevice
    var modelURL: URL? = nil
    var connected = true

    private var modelIdentity: String {
        "\(device.rawValue)-\(modelURL?.absoluteString ?? "builtin")"
    }

    var body: some View {
        BluetoothRealityStage(device: device, modelURL: modelURL, connected: connected)
            .id(modelIdentity)
            .saturation(connected ? 1 : 0.15)
            .opacity(connected ? 1 : 0.58)
            .animation(.easeInOut(duration: 0.3), value: connected)
    }
}

private struct BluetoothRealityStage: View {
    let device: MockBluetoothDevice
    let modelURL: URL?
    let connected: Bool

    @StateObject private var driver = BluetoothTurntableDriver()

    var body: some View {
        RealityView { content in
            let modelEntity = await Self.loadOrBuildEntity(device: device, modelURL: modelURL)
            guard !Task.isCancelled, !driver.isDisappeared else { return }

            let turntable = Entity()
            turntable.name = "turntableRoot"
            turntable.addChild(modelEntity)
            content.add(turntable)

            let key = PointLight()
            key.light.intensity = 1100
            key.light.color = .white
            key.position = SIMD3<Float>(0.3, 0.5, 1.1)
            content.add(key)

            let rim = PointLight()
            rim.light.intensity = 850
            rim.light.color = NSColor(red: 0.40, green: 0.72, blue: 1, alpha: 1)
            rim.position = SIMD3<Float>(-0.8, 0.1, -0.8)
            content.add(rim)

            let stageDriver = driver
            stageDriver.prepare(container: turntable, connected: connected)
            let subscription = content.subscribe(to: SceneEvents.Update.self) { [weak stageDriver, weak turntable] event in
                guard let stageDriver, let turntable else { return }
                stageDriver.step(deltaTime: event.deltaTime, container: turntable)
            }
            stageDriver.attach(subscription)
        } update: { _ in
            driver.setConnected(connected)
        }
        .background(.clear)
        .onChange(of: connected) { _, isConnected in
            driver.setConnected(isConnected)
        }
        .onDisappear {
            driver.markDisappeared()
        }
    }

    private static func loadOrBuildEntity(device: MockBluetoothDevice, modelURL: URL?) async -> Entity {
        if let modelURL {
            let accessing = modelURL.startAccessingSecurityScopedResource()
            defer {
                if accessing {
                    modelURL.stopAccessingSecurityScopedResource()
                }
            }
            if let loaded = try? await Entity(contentsOf: modelURL) {
                return normalizeModel(loaded)
            }
        }
        return makeDevice(device)
    }

    private static func normalizeModel(_ entity: Entity, targetExtent: Float = 0.72) -> Entity {
        let wrapper = Entity()
        wrapper.addChild(entity)
        let bounds = entity.visualBounds(relativeTo: wrapper)
        let extents = bounds.extents
        let maxExtent = max(extents.x, max(extents.y, extents.z))
        if maxExtent.isFinite && maxExtent > 0.0001 {
            let scaleFactor = targetExtent / maxExtent
            entity.scale *= SIMD3<Float>(repeating: scaleFactor)
            let normalizedBounds = entity.visualBounds(relativeTo: wrapper)
            entity.position -= normalizedBounds.center
        }
        return wrapper
    }

    private static func makeDevice(_ device: MockBluetoothDevice) -> ModelEntity {
        let root = ModelEntity()
        switch device {
        case .sony:
            let band = ModelEntity(mesh: .generateBox(size: [0.09, 0.52, 0.09], cornerRadius: 0.045), materials: [metal(0x262A30)])
            band.position = [0, 0.21, 0]
            let top = ModelEntity(mesh: .generateBox(size: [0.48, 0.09, 0.09], cornerRadius: 0.045), materials: [metal(0x262A30)])
            top.position = [0, 0.46, 0]
            root.addChild(band); root.addChild(top)
            for x: Float in [-0.25, 0.25] {
                let cup = ModelEntity(mesh: .generateSphere(radius: 0.15), materials: [metal(0x42464C)])
                cup.scale = [0.72, 1.1, 0.65]; cup.position = [x, -0.08, 0]
                root.addChild(cup)
            }
        case .airpods:
            let chargingCase = ModelEntity(mesh: .generateSphere(radius: 0.27), materials: [plastic(0xF0F2F3)])
            chargingCase.scale = [1.25, 0.68, 0.72]; chargingCase.position = [0, -0.22, 0]
            root.addChild(chargingCase)
            for x: Float in [-0.20, 0.20] {
                let bud = ModelEntity(mesh: .generateSphere(radius: 0.095), materials: [plastic(0xFFFFFF)])
                bud.scale = [1, 0.8, 0.82]; bud.position = [x, 0.16, 0]
                let stem = ModelEntity(mesh: .generateBox(size: [0.045, 0.25, 0.045], cornerRadius: 0.02), materials: [plastic(0xF7F8F8)])
                stem.position = [x, -0.02, 0]
                root.addChild(bud); root.addChild(stem)
            }
        case .bose:
            let body = ModelEntity(mesh: .generateSphere(radius: 0.34), materials: [metal(0x20272B)])
            body.scale = [1.42, 0.82, 0.78]
            root.addChild(body)
            for i in 0..<7 {
                let grille = ModelEntity(mesh: .generateBox(size: [0.012, 0.46, 0.018], cornerRadius: 0.006), materials: [metal(0x687176)])
                grille.position = [-0.31 + Float(i) * 0.10, 0, 0.27]
                root.addChild(grille)
            }
        }
        root.position = [0, 0, 0]
        return root
    }

    private static func metal(_ hex: UInt32) -> any RealityKit.Material { SimpleMaterial(color: color(hex), roughness: 0.34, isMetallic: true) }
    private static func plastic(_ hex: UInt32) -> any RealityKit.Material { SimpleMaterial(color: color(hex), roughness: 0.22, isMetallic: false) }
    private static func color(_ hex: UInt32) -> NSColor { NSColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) }
}

struct BluetoothBatteryRings: View {
    let device: MockBluetoothDevice
    var body: some View {
        HStack(spacing: 8) {
            if device == .airpods { ring("L", 0.82); ring("R", 0.76); ring("Case", 0.58) }
            else { ring("Battery", device == .sony ? 0.84 : 0.67) }
        }
    }
    private func ring(_ title: String, _ value: Double) -> some View {
        VStack(spacing: 3) {
            ZStack { Circle().stroke(.white.opacity(0.14), lineWidth: 3); Circle().trim(from: 0, to: value).stroke(.cyan, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90)); Text("\(Int(value * 100))").font(.system(size: 8, weight: .semibold, design: .rounded)) }
                .frame(width: 26, height: 26)
            Text(title).font(.system(size: 8)).foregroundStyle(.secondary)
        }
    }
}

struct BluetoothNotchSandbox: View {
    @ObservedObject var store = BluetoothProposalStore.shared
    var compact = false
    var body: some View {
        HStack(spacing: 12) {
            BluetoothDevice3DView(device: store.device, modelURL: store.customModelURL, connected: store.connected)
                .frame(width: compact ? 110 : 190, height: compact ? 125 : 175)
            VStack(alignment: .leading, spacing: 8) {
                Text(store.device.rawValue).font(.system(size: 14, weight: .semibold))
                Text(store.connected ? "Connected" : "Disconnected").font(.caption).padding(.horizontal, 9).padding(.vertical, 4).background(store.connected ? .green.opacity(0.2) : .white.opacity(0.12), in: Capsule())
                if store.showBattery { BluetoothBatteryRings(device: store.device) }
                HStack {
                    Button(store.connected ? "Disconnect" : "Connect") { store.connected ? store.disconnect() : store.connect() }
                    if compact { Button("Devices") { store.panelOpen.toggle() } }
                }.buttonStyle(.bordered)
                if store.panelOpen {
                    ForEach(MockBluetoothDevice.allCases) { d in
                        Button { store.device = d; store.connected = true } label: { Label(d.rawValue, systemImage: d.icon) }.buttonStyle(.plain)
                    }
                    Toggle("Audio output", isOn: $store.connected).toggleStyle(.switch).font(.caption)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Layout.horizontalPadding)
        .padding(.bottom, Layout.contentPadding)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.ultraThinMaterial.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}

struct BluetoothPeekCard: View {
    nonisolated static let cardSize = CGSize(width: 390, height: 120)
    @ObservedObject var store = BluetoothProposalStore.shared
    var body: some View {
        HStack(spacing: 8) {
            BluetoothDevice3DView(device: store.device, modelURL: store.customModelURL, connected: store.connected).frame(width: 110, height: 112)
            VStack(alignment: .leading, spacing: 6) {
                Text(store.device.rawValue).font(.system(size: 13, weight: .semibold))
                Text(store.connected ? "Connected" : "Disconnected").font(.caption)
                if store.showBattery { BluetoothBatteryRings(device: store.device) }
                Button(store.connected ? "Disconnect" : "Connect") { store.connected ? store.disconnect() : store.connect() }.buttonStyle(.borderedProminent).controlSize(.small)
            }
            Spacer()
        }
        .padding(12)
        .frame(width: Self.cardSize.width, height: Self.cardSize.height)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.2), lineWidth: 1))
        .foregroundStyle(.white)
        .onHover { hovering in
            store.setPeekHovering(hovering)
        }
        .onDisappear {
            store.peekHovering = false
        }
    }
}
#endif
