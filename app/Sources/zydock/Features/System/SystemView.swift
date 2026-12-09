import SwiftUI
import AppKit

struct SystemView: View {
    @ObservedObject var metrics: MetricsPoller
    var isExpanded: Bool = true

    var body: some View {
        GeometryReader { geo in
            let available = geo.size.width - Layout.horizontalPadding * 2 - 1
            let m = metrics.metrics
            let ramFraction = m.map { $0.memTotalGB > 0 ? $0.memUsedGB / $0.memTotalGB : 0 } ?? 0
            let ramText = m.map { String(format: "%.1f/%.0fG", $0.memUsedGB, $0.memTotalGB) } ?? "–"

            HStack(spacing: 0) {
                column(
                    label: "CPU",
                    valueText: m.map { String(format: "%.0f%%", $0.cpuUsage) } ?? "–",
                    fraction: m.map { $0.cpuUsage / 100.0 } ?? 0,
                    history: metrics.cpuHistory,
                    procs: Array((m?.topCPU ?? []).prefix(5)),
                    procValue: { $0.cpuPct }
                )
                .padding(.trailing, 10)
                .frame(width: available / 2)

                Rectangle()
                    .fill(Color.white.opacity(0.1))
                    .frame(width: 1)
                    .padding(.vertical, 6)

                column(
                    label: "RAM",
                    valueText: ramText,
                    fraction: ramFraction,
                    history: metrics.ramHistory,
                    procs: Array((m?.topMem ?? []).prefix(5)),
                    procValue: { $0.memPct }
                )
                .padding(.leading, 10)
                .frame(width: available / 2)
            }
            .padding(.horizontal, Layout.horizontalPadding)
            .padding(.top, 2)
            .padding(.bottom, Layout.contentPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func column(
        label: String,
        valueText: String,
        fraction: Double,
        history: [Double],
        procs: [ProcessInfo],
        procValue: @escaping (ProcessInfo) -> Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            MetricHeaderButton(
                label: label,
                valueText: valueText,
                fraction: fraction,
                history: history,
                isExpanded: isExpanded,
                action: openActivityMonitor
            )
            processRows(procs: procs, value: procValue)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func processRows(procs: [ProcessInfo], value: @escaping (ProcessInfo) -> Double) -> some View {
        VStack(spacing: 2) {
            ForEach(procs) { proc in
                HStack(spacing: 6) {
                    Text(proc.name)
                        .font(.system(size: Typography.secondary))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text(String(format: "%.1f%%", value(proc)))
                        .font(.system(size: Typography.secondary, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
        }
    }

    private func openActivityMonitor() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

// MARK: - Load tint

private enum MetricTint {
    static let amber = Color(red: 0.902, green: 0.624, blue: 0.000)
    static let high = Color(red: 0.95, green: 0.36, blue: 0.34)

    static func color(for fraction: Double) -> Color {
        if fraction >= 0.88 { return high }
        if fraction >= 0.70 { return amber }
        return Color.white.opacity(0.75)
    }
}

// MARK: - Header with inline sparkline & Activity Monitor launch

private struct MetricHeaderButton: View {
    let label: String
    let valueText: String
    let fraction: Double
    let history: [Double]
    let isExpanded: Bool
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tint: Color { MetricTint.color(for: fraction) }
    private var shouldAnimate: Bool { isExpanded && !reduceMotion }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Text(label)
                        .font(.system(size: Typography.primary, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(hovering ? 0.85 : 0.5))

                    SparklineView(samples: history, tint: tint, animate: shouldAnimate)
                        .frame(maxWidth: .infinity)
                        .frame(height: 12)
                        .padding(.horizontal, 2)

                    Text(valueText)
                        .font(.system(size: Typography.primary, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.85))
                        .contentTransition(.numericText())
                        .animation(shouldAnimate ? .snappy(duration: 0.25) : nil, value: valueText)
                        .fixedSize()
                }
                MetricBar(value: fraction, animate: shouldAnimate)
                    .frame(height: 4)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.white.opacity(hovering ? 0.07 : 0))
            )
            .padding(.horizontal, -5)
            .padding(.vertical, -3)
            .contentShape(Rectangle())
        }
        .buttonStyle(NotchPressStyle())
        .help("Open Activity Monitor")
        .onHover { entering in
            withAnimation(.easeInOut(duration: 0.14)) {
                hovering = entering
            }
        }
    }
}

// MARK: - Animated, load-tinted usage bar

struct MetricBar: View {
    var value: Double
    var animate: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var clamped: Double { min(1, max(0, value)) }
    private var tint: Color { MetricTint.color(for: clamped) }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.12))
                Capsule()
                    .fill(tint)
                    .frame(width: geo.size.width * clamped)
                    .shadow(color: tint.opacity(clamped >= 0.88 ? 0.55 : 0), radius: 3)
            }
            .animation(animate && !reduceMotion ? .easeOut(duration: 0.4) : nil, value: clamped)
        }
    }
}

// MARK: - Mini history sparkline

private struct SparklineView: View {
    let samples: [Double]
    let tint: Color
    var animate: Bool = true

    var body: some View {
        GeometryReader { geo in
            if samples.count >= 2 {
                let points = plotPoints(in: geo.size)
                ZStack {
                    areaPath(points: points, height: geo.size.height)
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.24), tint.opacity(0.0)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    linePath(points: points)
                        .stroke(
                            tint.opacity(0.55),
                            style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round)
                        )
                }
                .animation(animate ? .easeOut(duration: 0.35) : nil, value: samples)
            }
        }
        .allowsHitTesting(false)
    }

    private func plotPoints(in size: CGSize) -> [CGPoint] {
        let insetY: CGFloat = 1
        let usableH = max(1, size.height - insetY * 2)
        let stepX = size.width / CGFloat(max(1, samples.count - 1))
        return samples.enumerated().map { idx, sample in
            let clamped = min(1, max(0, sample))
            let x = CGFloat(idx) * stepX
            let y = insetY + usableH * (1 - CGFloat(clamped))
            return CGPoint(x: x, y: y)
        }
    }

    private func linePath(points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for i in 1..<points.count {
            let prev = points[i - 1]
            let curr = points[i]
            let mid = CGPoint(x: (prev.x + curr.x) / 2, y: (prev.y + curr.y) / 2)
            path.addQuadCurve(to: mid, control: prev)
        }
        if let last = points.last {
            path.addLine(to: last)
        }
        return path
    }

    private func areaPath(points: [CGPoint], height: CGFloat) -> Path {
        var path = linePath(points: points)
        guard let first = points.first, let last = points.last else { return path }
        path.addLine(to: CGPoint(x: last.x, y: height))
        path.addLine(to: CGPoint(x: first.x, y: height))
        path.closeSubpath()
        return path
    }
}
