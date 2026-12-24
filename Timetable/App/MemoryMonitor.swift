import Darwin
import Foundation
import Observation

/// RAM readings, refreshed by StatsPulse: used vs total (as Activity Monitor counts it), memory pressure and swap.
@Observable @MainActor
final class MemoryMonitor {
    enum Pressure: Equatable {
        case normal, warning, critical
        var label: String {
            switch self { case .normal: "Normal"; case .warning: "Under pressure"; case .critical: "Critical" }
        }
    }

    struct Reading: Equatable {
        var totalBytes: Double
        /// App memory + wired + compressed, like Activity Monitor's "Memory Used".
        var usedBytes: Double
        var compressedBytes: Double
        var swapUsedBytes: Double
        var pressure: Pressure
        var fraction: Double { totalBytes == 0 ? 0 : min(1, usedBytes / totalBytes) }
    }

    private(set) var reading = Reading(totalBytes: 0, usedBytes: 0, compressedBytes: 0, swapUsedBytes: 0, pressure: .normal)

    func update() {
        var r = reading
        r.totalBytes = Double(ProcessInfo.processInfo.physicalMemory)

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        if ok == KERN_SUCCESS {
            var pageSize: vm_size_t = 0
            host_page_size(mach_host_self(), &pageSize)
            let page = Double(pageSize)
            let app = Double(stats.internal_page_count) - Double(stats.purgeable_count)
            r.compressedBytes = Double(stats.compressor_page_count) * page
            r.usedBytes = (app + Double(stats.wire_count) + Double(stats.compressor_page_count)) * page
        }

        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 { r.swapUsedBytes = Double(swap.xsu_used) }

        var level: Int32 = 1
        var lsize = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &lsize, nil, 0) == 0 {
            r.pressure = level >= 4 ? .critical : level >= 2 ? .warning : .normal
        } else {
            r.pressure = r.fraction > 0.92 ? .warning : .normal
        }
        if r != reading { reading = r }
    }

    static func gb(_ bytes: Double) -> String { String(format: bytes >= 10e9 ? "%.0f GB" : "%.1f GB", bytes / 1_073_741_824) }
}
