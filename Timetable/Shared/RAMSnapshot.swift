import Darwin
import Foundation

/// One-off RAM reading (used like Activity Monitor's "Memory Used"), shared by the app and the widget.
enum RAMSnapshot {
    struct Value { var used: Double; var total: Double; var fraction: Double { total == 0 ? 0 : min(1, used / total) } }

    static func now() -> Value {
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard ok == KERN_SUCCESS else { return Value(used: 0, total: total) }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let page = Double(pageSize)
        let app = Double(stats.internal_page_count) - Double(stats.purgeable_count)
        return Value(used: (app + Double(stats.wire_count) + Double(stats.compressor_page_count)) * page, total: total)
    }

    /// Truly free memory right now (not holding anything, not even cache).
    static func freeBytes() -> Double {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        return ok == KERN_SUCCESS ? Double(stats.free_count) * Double(vm_kernel_page_size) : 0
    }

    /// Where the widget's "Free up RAM" button sends you: the app runs the cleaner.
    static let freeURL = URL(string: "buddytimetable://free-ram")!

    /// Last clean-up result, so the widget can show it.
    static var lastFreed: (bytes: Double, at: Date)? {
        get {
            let d = UserDefaults(suiteName: "group.com.osk.timetable")
            guard let at = d?.object(forKey: "ramFreedAt") as? Date else { return nil }
            return (d?.double(forKey: "ramFreedBytes") ?? 0, at)
        }
        set {
            let d = UserDefaults(suiteName: "group.com.osk.timetable")
            d?.set(newValue?.bytes, forKey: "ramFreedBytes"); d?.set(newValue?.at, forKey: "ramFreedAt")
        }
    }

    static func gb(_ bytes: Double) -> String { String(format: abs(bytes) >= 10e9 ? "%.0f GB" : "%.1f GB", bytes / 1_073_741_824) }
}
