import Darwin
import Foundation
import Observation

/// Live Mac stats for the System tab: CPU load, disk space, network speed, uptime and heat.
/// RAM and battery come from MemoryMonitor and BatteryMonitor.
@Observable @MainActor
final class SystemStats {
    struct Disk: Equatable { var total: Double = 0; var free: Double = 0; var used: Double { max(0, total - free) }
        var fraction: Double { total == 0 ? 0 : used / total } }

    private(set) var cpu: Double = 0            // 0...1, all cores
    private(set) var cpuHistory: [Double] = []
    private(set) var cores = ProcessInfo.processInfo.activeProcessorCount
    private(set) var disk = Disk()
    private(set) var downPerSec: Double = 0
    private(set) var upPerSec: Double = 0
    private(set) var uptime: TimeInterval = 0
    private(set) var thermal: ProcessInfo.ThermalState = .nominal
    private(set) var top: [CPUWatcher.Hog] = []

    @ObservationIgnored private var lastTicks: [UInt64]?
    @ObservationIgnored private var lastNet: (UInt64, UInt64, Date)?
    @ObservationIgnored private var tick = 0

    /// Called by StatsPulse, which decides how often.
    func update(listProcesses: Bool) {
        if let c = cpuLoad() { cpu = c; cpuHistory.append(c); if cpuHistory.count > 60 { cpuHistory.removeFirst() } }
        net()
        uptime = ProcessInfo.processInfo.systemUptime
        thermal = ProcessInfo.processInfo.thermalState
        if tick % 4 == 0 { diskSpace() }
        if listProcesses, tick % 2 == 0 {
            Task.detached(priority: .utility) {
                let rows = CPUWatcher.snapshot().sorted { $0.cpu > $1.cpu }.prefix(8).map { $0 }
                await MainActor.run { self.top = rows }
            }
        }
        tick += 1
    }

    // MARK: CPU — share of non-idle ticks across every core since the last reading.
    private func cpuLoad() -> Double? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        var busy: UInt64 = 0, all: UInt64 = 0
        for i in 0..<Int(count) {
            let b = i * Int(CPU_STATE_MAX)
            let user = UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_USER)]))
            let sys = UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_SYSTEM)]))
            let nice = UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_NICE)]))
            let idle = UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_IDLE)]))
            busy += user + sys + nice; all += user + sys + nice + idle
        }
        defer { lastTicks = [busy, all] }
        guard let last = lastTicks, all > last[1] else { return nil }
        return min(1, Double(busy &- last[0]) / Double(all - last[1]))
    }

    // MARK: Disk — "available" counts purgeable space the way Finder does.
    private func diskSpace() {
        let url = URL(fileURLWithPath: "/")
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]) else { return }
        disk = Disk(total: Double(v.volumeTotalCapacity ?? 0), free: Double(v.volumeAvailableCapacityForImportantUsage ?? 0))
    }

    // MARK: Network — bytes in/out across Wi-Fi and Ethernet interfaces.
    private func net() {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return }
        defer { freeifaddrs(addrs) }
        var inB: UInt64 = 0, outB: UInt64 = 0
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let a = p {
            let name = String(cString: a.pointee.ifa_name)
            if a.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), name.hasPrefix("en"),
               let data = a.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                inB += UInt64(data.pointee.ifi_ibytes); outB += UInt64(data.pointee.ifi_obytes)
            }
            p = a.pointee.ifa_next
        }
        let now = Date()
        if let (i, o, t) = lastNet {
            let dt = now.timeIntervalSince(t)
            if dt > 0, inB >= i, outB >= o { downPerSec = Double(inB - i) / dt; upPerSec = Double(outB - o) / dt }
        }
        lastNet = (inB, outB, now)
    }

    static func bytes(_ b: Double) -> String { ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file) }
    static func speed(_ b: Double) -> String { bytes(b) + "/s" }
    static func duration(_ t: TimeInterval) -> String {
        let d = Int(t) / 86400, h = Int(t) % 86400 / 3600, m = Int(t) % 3600 / 60
        return d > 0 ? "\(d)d \(h)h" : h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }
}
