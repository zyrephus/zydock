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
    @Published var peekVisible = false
    @Published var peekHovering = false
    @Published var showBattery = true
    @Published var customModelURL: URL?
    @Published var generation = 0
    private var dismissTask: DispatchWorkItem?

    func connect() { connected = true; triggerPeek() }
    func disconnect() { connected = false; triggerPeek() }
    func triggerPeek() {
        dismissTask?.cancel(); peekVisible = true
        scheduleDismiss()
    }
    func scheduleDismiss() {
        dismissTask?.cancel()
        guard !peekHovering else { return }
        let task = DispatchWorkItem { [weak self] in
            guard let self, !self.peekHovering else { return }
            self.peekVisible = false
        }
        dismissTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: task)
    }
    func setPeekHovering(_ hovering: Bool) {
        peekHovering = hovering
        if hovering { dismissTask?.cancel() } else { scheduleDismiss() }
    }
}

struct BluetoothDevice3DView: View {
    let device: MockBluetoothDevice
    var modelURL: URL? = nil
    var connected = true
    @State private var spin = false
    @State private var appeared = false

    var body: some View {
        RealityView { content in
            if let modelURL, let model = try? await ModelEntity(contentsOf: modelURL) {
                model.scale = SIMD3<Float>(repeating: 0.75)
                content.add(model)
            } else {
                let root = makeDevice()
                content.add(root)
            }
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
        } update: { content in
            guard let entity = content.entities.first else { return }
            entity.transform.rotation = simd_quatf(angle: spin ? .pi * 2 : 0, axis: [0, 1, 0])
        }
        .background(.clear)
        .scaleEffect(connected ? (appeared ? 1 : 0.72) : 0.72)
        .saturation(connected ? 1 : 0.15)
        .opacity(connected ? 1 : 0.62)
        .onAppear { withAnimation(.spring(response: 0.55, dampingFraction: 0.68)) { appeared = true }; withAnimation(.linear(duration: 8).repeatForever(autoreverses: false)) { spin = true } }
        .onChange(of: device) { _, _ in appeared = false; withAnimation(.spring(response: 0.55, dampingFraction: 0.68)) { appeared = true } }
    }

    private func makeDevice() -> ModelEntity {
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

    private func metal(_ hex: UInt32) -> any RealityKit.Material { SimpleMaterial(color: color(hex), roughness: 0.34, isMetallic: true) }
    private func plastic(_ hex: UInt32) -> any RealityKit.Material { SimpleMaterial(color: color(hex), roughness: 0.22, isMetallic: false) }
    private func color(_ hex: UInt32) -> NSColor { NSColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) }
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
        .padding(12).frame(width: 390, height: 120).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.2), lineWidth: 1)).foregroundStyle(.white)
        .onHover { hovering in
            store.setPeekHovering(hovering)
        }
    }
}
#endif
