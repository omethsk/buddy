import AppKit
import Darwin
import Foundation
import WidgetKit

/// "Free up RAM", the way memory cleaners do it without admin rights: briefly claim the memory macOS is
/// holding as cache (inactive, purgeable and speculative pages) so it drops that cache, then hand it all back.
/// It stops early if memory pressure rises, so it never pushes your open apps into swap.
@MainActor
enum MemoryCleaner {
    private(set) static var isRunning = false

    struct HeavyApp: Identifiable { let id: pid_t; let name: String; let bytes: Double; let app: NSRunningApplication }

    @discardableResult
    static func freeUp() async -> Double {
        guard !isRunning else { return 0 }
        isRunning = true
        defer { isRunning = false }
        let before = RAMSnapshot.freeBytes()
        await Task.detached(priority: .utility) { squeeze() }.value
        try? await Task.sleep(for: .seconds(1))
        let freed = max(0, RAMSnapshot.freeBytes() - before)
        RAMSnapshot.lastFreed = (freed, Date())
        WidgetCenter.shared.reloadTimelines(ofKind: "MemoryWidget")
        return freed
    }

    nonisolated private static func squeeze() {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        let page = Int(vm_kernel_page_size)
        let reclaimable = (Int(stats.free_count) + Int(stats.inactive_count) + Int(stats.purgeable_count) + Int(stats.speculative_count)) * page
        let chunk = 128 << 20
        // Leave a 1 GB cushion so nothing in use gets pushed out.
        let target = max(0, reclaimable - (1 << 30))
        var blocks: [UnsafeMutableRawPointer] = []
        var taken = 0
        while taken + chunk <= target {
            var level: Int32 = 1; var size = MemoryLayout<Int32>.size
            if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0, level >= 2 { break }
            guard let p = mmap(nil, chunk, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0), p != MAP_FAILED else { break }
            // Touch every page so it's really claimed.
            var o = 0; while o < chunk { p.storeBytes(of: 1, toByteOffset: o, as: UInt8.self); o += page }
            blocks.append(p); taken += chunk
        }
        blocks.forEach { munmap($0, chunk) }
        malloc_zone_pressure_relief(nil, 0)
    }

    /// The apps holding the most memory right now (what's actually worth quitting).
    static func heavyApps(limit: Int = 5) -> [HeavyApp] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }
            .compactMap { app -> HeavyApp? in
                var info = rusage_info_v4()
                let r = withUnsafeMutablePointer(to: &info) {
                    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(app.processIdentifier, RUSAGE_INFO_V4, $0) }
                }
                guard r == 0 else { return nil }
                return HeavyApp(id: app.processIdentifier, name: app.localizedName ?? "App", bytes: Double(info.ri_phys_footprint), app: app)
            }
            .sorted { $0.bytes > $1.bytes }
            .prefix(limit).map { $0 }
    }
}
