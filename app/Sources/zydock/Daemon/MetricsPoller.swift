import Foundation
import Darwin

struct ProcessInfo: Codable, Identifiable {
    let pid: Int
    let name: String
    let cpuPct: Double
    let memPct: Double

    var id: Int { pid }

    enum CodingKeys: String, CodingKey {
        case pid, name
        case cpuPct = "cpu_pct"
        case memPct = "mem_pct"
    }

    init(pid: Int, name: String, cpuPct: Double, memPct: Double) {
        self.pid = pid
        self.name = name
        self.cpuPct = cpuPct
        self.memPct = memPct
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pid = try container.decode(Int.self, forKey: .pid)
        name = try container.decode(String.self, forKey: .name)
        cpuPct = try container.decodeIfPresent(Double.self, forKey: .cpuPct) ?? 0
        memPct = try container.decodeIfPresent(Double.self, forKey: .memPct) ?? 0
    }
}

struct SystemMetrics: Codable {
    let cpuUsage: Double
    let memUsedGB: Double
    let memTotalGB: Double
    let collectedAt: Int64
    let topCPU: [ProcessInfo]
    let topMem: [ProcessInfo]

    enum CodingKeys: String, CodingKey {
        case cpuUsage = "cpu_usage"
        case memUsedGB = "mem_used_gb"
        case memTotalGB = "mem_total_gb"
        case collectedAt = "collected_at"
        case topCPU = "top_cpu"
        case topMem = "top_mem"
    }

    init(
        cpuUsage: Double,
        memUsedGB: Double,
        memTotalGB: Double,
        collectedAt: Int64,
        topCPU: [ProcessInfo],
        topMem: [ProcessInfo]
    ) {
        self.cpuUsage = cpuUsage
        self.memUsedGB = memUsedGB
        self.memTotalGB = memTotalGB
        self.collectedAt = collectedAt
        self.topCPU = topCPU
        self.topMem = topMem
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cpuUsage = try container.decode(Double.self, forKey: .cpuUsage)
        memUsedGB = try container.decode(Double.self, forKey: .memUsedGB)
        memTotalGB = try container.decode(Double.self, forKey: .memTotalGB)
        collectedAt = try container.decode(Int64.self, forKey: .collectedAt)
        topCPU = try container.decodeIfPresent([ProcessInfo].self, forKey: .topCPU) ?? []
        topMem = try container.decodeIfPresent([ProcessInfo].self, forKey: .topMem) ?? []
    }
}

class MetricsPoller: ObservableObject {
    @Published var metrics: SystemMetrics?
    /// Normalized 0...1 history (~60s at 3s polling intervals).
    @Published private(set) var cpuHistory: [Double] = []
    @Published private(set) var ramHistory: [Double] = []

    private struct CPUTicks {
        let user: UInt32
        let system: UInt32
        let idle: UInt32
        let nice: UInt32
    }

    private let queue = DispatchQueue(label: "com.wilson.zydock.metrics", qos: .utility)
    private let historyLimit = 20
    private let bytesPerGB = 1024.0 * 1024.0 * 1024.0
    private let hostPort: host_t = mach_host_self()
    private let timebaseNumer: UInt64
    private let timebaseDenom: UInt64

    private var timer: DispatchSourceTimer?
    private var previousCPUTicks: CPUTicks?
    private var previousProcCPUTimeNs: [pid_t: UInt64] = [:]
    private var previousSampleUptimeNs: UInt64?

    init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        timebaseNumer = UInt64(info.numer)
        timebaseDenom = UInt64(max(info.denom, 1))
    }

    deinit {
        stop()
        mach_port_deallocate(mach_task_self_, hostPort)
    }

    func start() {
        stop()
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: 3.0, leeway: .milliseconds(250))
        source.setEventHandler { [weak self] in
            self?.sampleAndPublish()
        }
        timer = source
        source.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    private func sampleAndPublish() {
        let totalMemBytes = Foundation.ProcessInfo.processInfo.physicalMemory
        let memTotalGB = Double(totalMemBytes) / bytesPerGB
        let memUsedGB = sampleMemoryUsedGB(totalGB: memTotalGB)
        let cpuUsage = sampleCPUUsage()
        let (topCPU, topMem) = sampleTopProcesses(totalMemBytes: totalMemBytes)

        let sample = SystemMetrics(
            cpuUsage: cpuUsage,
            memUsedGB: memUsedGB,
            memTotalGB: memTotalGB,
            collectedAt: Int64(Date().timeIntervalSince1970),
            topCPU: topCPU,
            topMem: topMem
        )

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.metrics = sample
            self.recordHistory(from: sample)
        }
    }

    private func sampleCPUUsage() -> Double {
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        var cpuLoad = host_cpu_load_info_data_t()
        let kr = withUnsafeMutablePointer(to: &cpuLoad) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(hostPort, HOST_CPU_LOAD_INFO, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0.0 }

        let current = CPUTicks(
            user: cpuLoad.cpu_ticks.0,
            system: cpuLoad.cpu_ticks.1,
            idle: cpuLoad.cpu_ticks.2,
            nice: cpuLoad.cpu_ticks.3
        )

        let pct: Double
        if let prev = previousCPUTicks {
            let dUser = UInt64(current.user &- prev.user)
            let dSystem = UInt64(current.system &- prev.system)
            let dIdle = UInt64(current.idle &- prev.idle)
            let dNice = UInt64(current.nice &- prev.nice)
            let active = dUser + dSystem + dNice
            let total = active + dIdle
            pct = total > 0 ? (Double(active) / Double(total)) * 100.0 : 0.0
        } else {
            let active = UInt64(current.user) + UInt64(current.system) + UInt64(current.nice)
            let total = active + UInt64(current.idle)
            pct = total > 0 ? (Double(active) / Double(total)) * 100.0 : 0.0
        }

        previousCPUTicks = current
        return min(100.0, max(0.0, pct))
    }

    private func sampleMemoryUsedGB(totalGB: Double) -> Double {
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        var vmStat = vm_statistics64_data_t()
        let kr = withUnsafeMutablePointer(to: &vmStat) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(hostPort, HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0.0 }

        let internalPages = UInt64(vmStat.internal_page_count)
        let purgeablePages = UInt64(vmStat.purgeable_count)
        let appPages = internalPages > purgeablePages ? (internalPages - purgeablePages) : 0
        let usedPages = appPages + UInt64(vmStat.wire_count) + UInt64(vmStat.compressor_page_count)
        let usedBytes = usedPages * UInt64(vm_kernel_page_size)
        return min(totalGB, Double(usedBytes) / bytesPerGB)
    }

    private func sampleTopProcesses(totalMemBytes: UInt64) -> ([ProcessInfo], [ProcessInfo]) {
        let nowUptimeNs = DispatchTime.now().uptimeNanoseconds
        let elapsedSeconds: Double? = previousSampleUptimeNs.map { prev in
            nowUptimeNs > prev ? Double(nowUptimeNs - prev) / 1_000_000_000.0 : 0.0
        }
        previousSampleUptimeNs = nowUptimeNs

        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else {
            previousProcCPUTimeNs.removeAll()
            return ([], [])
        }

        let bufferCount = Int(estimatedCount) + 64
        var pids = [pid_t](repeating: 0, count: bufferCount)
        let actualCount = pids.withUnsafeMutableBytes { buf in
            proc_listallpids(buf.baseAddress, Int32(buf.count))
        }
        guard actualCount > 0 else {
            previousProcCPUTimeNs.removeAll()
            return ([], [])
        }

        let pidCount = min(Int(actualCount), pids.count)
        let taskInfoSize = Int32(MemoryLayout<proc_taskinfo>.size)
        var currentProcCPUTimeNs: [pid_t: UInt64] = [:]
        currentProcCPUTimeNs.reserveCapacity(pidCount)

        var processes: [ProcessInfo] = []
        processes.reserveCapacity(pidCount)
        var nameBuffer = [CChar](repeating: 0, count: 256)

        for i in 0..<pidCount {
            let pid = pids[i]
            if pid <= 0 { continue }

            var taskInfo = proc_taskinfo()
            let infoBytes = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, taskInfoSize)
            guard infoBytes == taskInfoSize else { continue }

            let totalTicks = taskInfo.pti_total_user &+ taskInfo.pti_total_system
            let totalCPUTimeNs =
                (totalTicks / timebaseDenom) &* timebaseNumer &+
                ((totalTicks % timebaseDenom) &* timebaseNumer) / timebaseDenom
            currentProcCPUTimeNs[pid] = totalCPUTimeNs

            nameBuffer.withUnsafeMutableBufferPointer { buf in
                buf.initialize(repeating: 0)
            }
            let nameLen = proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
            guard nameLen > 0 else { continue }
            nameBuffer[nameBuffer.count - 1] = 0
            let name = String(cString: nameBuffer).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }

            let memPct = totalMemBytes > 0
                ? (Double(taskInfo.pti_resident_size) / Double(totalMemBytes)) * 100.0
                : 0.0

            var cpuPct = 0.0
            if let prevNs = previousProcCPUTimeNs[pid],
               let elapsed = elapsedSeconds,
               elapsed > 0,
               totalCPUTimeNs >= prevNs {
                let deltaNs = Double(totalCPUTimeNs - prevNs)
                cpuPct = (deltaNs / (elapsed * 1_000_000_000.0)) * 100.0
            }

            processes.append(
                ProcessInfo(
                    pid: Int(pid),
                    name: name,
                    cpuPct: cpuPct,
                    memPct: memPct
                )
            )
        }

        previousProcCPUTimeNs = currentProcCPUTimeNs

        let topCPU = Array(processes.sorted { $0.cpuPct > $1.cpuPct }.prefix(5))
        let topMem = Array(processes.sorted { $0.memPct > $1.memPct }.prefix(5))
        return (topCPU, topMem)
    }

    private func recordHistory(from m: SystemMetrics) {
        let cpu = min(1, max(0, m.cpuUsage / 100.0))
        let ram = m.memTotalGB > 0 ? min(1, max(0, m.memUsedGB / m.memTotalGB)) : 0
        cpuHistory.append(cpu)
        if cpuHistory.count > historyLimit { cpuHistory.removeFirst(cpuHistory.count - historyLimit) }
        ramHistory.append(ram)
        if ramHistory.count > historyLimit { ramHistory.removeFirst(ramHistory.count - historyLimit) }
    }
}
