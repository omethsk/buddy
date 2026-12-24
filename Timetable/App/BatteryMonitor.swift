import Foundation
import IOKit
import IOKit.ps
import Observation

/// Battery readings, refreshed by StatsPulse: level, power draw and time estimates.
@Observable @MainActor
final class BatteryMonitor {
    struct Reading: Equatable {
        var percent: Int
        var isCharging: Bool
        var isPluggedIn: Bool
        /// Power the Mac is using, in watts.
        var systemWatts: Double?
        /// Power flowing into (+) or out of (−) the battery, in watts.
        var batteryWatts: Double?
        var adapterWatts: Int?
        /// Minutes until empty (on battery) or full (charging); nil while macOS is still estimating.
        var minutesRemaining: Int?
        var hasBattery: Bool
    }

    private(set) var reading = Reading(percent: 0, isCharging: false, isPluggedIn: false, hasBattery: false)
    @ObservationIgnored private let smc = SMCPower()
    @ObservationIgnored private var avgDraw = 0.0
    @ObservationIgnored private var drawAt = Date.distantPast

    func update() {
        var r = Reading(percent: 0, isCharging: false, isPluggedIn: false, hasBattery: false)

        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                      (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
                r.hasBattery = true
                let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
                let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
                r.percent = max > 0 ? Int((Double(cur) / Double(max) * 100).rounded()) : cur
                r.isCharging = d[kIOPSIsChargingKey] as? Bool ?? false
                r.isPluggedIn = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
                let key = r.isCharging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
                if r.isCharging, let m = d[key] as? Int, m > 0 { r.minutesRemaining = m }
            }
        }

        if let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
            r.adapterWatts = adapter[kIOPSPowerAdapterWattsKey] as? Int
        }

        // Live power figures come from the smart battery's registry entry.
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            // macOS's headline estimate can be wildly optimistic (e.g. 18h); the battery's own
            // average-based figure tracks real use, so prefer it while discharging.
            if !r.isPluggedIn, let avg = IORegistryEntryCreateCFProperty(service, "AvgTimeToEmpty" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Int, avg > 0, avg < 65535 { r.minutesRemaining = avg }
            var props: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let p = props?.takeRetainedValue() as? [String: Any] {
                let mV = (p["Voltage"] as? Int) ?? (p["AppleRawBatteryVoltage"] as? Int)
                // Negative currents arrive as huge unsigned numbers; read them as signed.
                let signed = { (k: String) -> Int? in (p[k] as? NSNumber).map { Int(Int64(bitPattern: $0.uint64Value)) } }
                let mA = signed("InstantAmperage") ?? signed("Amperage")
                // No estimate yet (just unplugged)? Work it out: charge left ÷ smoothed current draw.
                if !r.isPluggedIn, let a = mA, a < 0 {
                    // Smooth by elapsed time, so the figure settles the same however often we look.
                    let keep = pow(0.95, min(600, Date().timeIntervalSince(drawAt)))
                    drawAt = Date()
                    avgDraw = avgDraw == 0 ? Double(-a) : avgDraw * keep + Double(-a) * (1 - keep)
                    let left = (p["AppleRawCurrentCapacity"] as? Int) ?? ((p["BatteryData"] as? [String: Any])?["RemainingCapacity"] as? Int)
                    if r.minutesRemaining == nil, let left, avgDraw > 50 { r.minutesRemaining = Int(Double(left) / avgDraw * 60) }
                } else if r.isPluggedIn { avgDraw = 0 }
                if let mV, let mA { r.batteryWatts = Double(mV) * Double(mA) / 1_000_000 }
                if let t = p["PowerTelemetryData"] as? [String: Any], let mW = t["SystemPowerIn"] as? Int, mW > 0 {
                    r.systemWatts = Double(mW) / 1000
                }
            }
        }
        // On battery, what the Mac uses is what the battery gives.
        if r.systemWatts == nil || !r.isPluggedIn, let b = r.batteryWatts, b < 0 {
            r.systemWatts = -b
        }
        // The SMC's live figure updates every second; prefer it over the slower battery readings.
        if let live = smc?.systemWatts() { r.systemWatts = live }
        if reading != r { reading = r }
    }
}
