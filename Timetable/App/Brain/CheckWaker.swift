import AppKit
import Foundation
import IOKit.pwr_mgt

/// Makes the 6 AM / 6 PM checks happen even when the Mac is asleep with the lid closed:
/// asks macOS to wake the Mac at 5:58 and 17:58 (`pmset schedule wake`, allowed without a password by
/// /etc/sudoers.d/buddy-wake), then keeps it awake just long enough to run the checks.
@MainActor
final class CheckWaker {
    static let shared = CheckWaker()
    private var assertion: IOPMAssertionID = 0
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { CheckWaker.shared.woke() }
        }
        scheduleWakes()
    }

    /// Anything being watched? Then book the next two wake-ups.
    func scheduleWakes() {
        guard !Watches.shared.watches.isEmpty else { return }
        let booked = Self.run("/usr/bin/pmset", ["-g", "sched"]) ?? ""
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "MM/dd/yy HH:mm:ss"
        let cal = Calendar.current
        let now = Date()
        var next: [Date] = []
        for dayOffset in 0...1 {
            for h in [5, 17] {
                guard let d = cal.date(byAdding: .day, value: dayOffset, to: now),
                      let t = cal.date(bySettingHour: h, minute: 58, second: 0, of: d), t > now.addingTimeInterval(60) else { continue }
                next.append(t)
            }
        }
        for t in next.sorted().prefix(2) {
            let stamp = f.string(from: t)
            // pmset lists times as MM/dd/yyyy; match on the time and day to avoid booking twice.
            let shown = DateFormatter(); shown.locale = f.locale; shown.dateFormat = "MM/dd/yyyy HH:mm:ss"
            if booked.contains(shown.string(from: t)) { continue }
            _ = Self.run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "schedule", "wake", stamp])
        }
    }

    /// Is the password-free wake rule installed?
    static var canSchedule: Bool { FileManager.default.fileExists(atPath: "/etc/sudoers.d/buddy-wake") }

    private func woke() {
        // Hold the Mac awake for up to 4 minutes (works in a lid-closed "dark wake" too), give Wi-Fi a moment, then check.
        if assertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn), "Buddy is checking what you asked it to watch" as CFString, &assertion)
        }
        Task {
            try? await Task.sleep(for: .seconds(15))
            await Watches.shared.tick()
            scheduleWakes()
            try? await Task.sleep(for: .seconds(5))
            if assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 240) { [weak self] in
            guard let self, self.assertion != 0 else { return }
            IOPMAssertionRelease(self.assertion); self.assertion = 0
        }
    }

    @discardableResult
    nonisolated static func run(_ path: String, _ args: [String]) -> String? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }
}
