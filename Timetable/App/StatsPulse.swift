import AppKit
import IOKit.ps

extension Notification.Name {
    /// The Mac was plugged in or unplugged, or Low Power Mode changed.
    static let powerChanged = Notification.Name("buddyPowerChanged")
}

/// Whether Buddy should go easy on the battery right now.
@MainActor
enum PowerSaver {
    private(set) static var onCharger = LidMode.onCharger
    private(set) static var saving = !LidMode.onCharger || ProcessInfo.processInfo.isLowPowerModeEnabled
    private static var source: CFRunLoopSource?

    /// macOS tells us when power changes, so nothing has to poll for it.
    static func start() {
        guard source == nil else { return }
        if let s = IOPSCreateLimitedPowerNotification({ _ in Task { @MainActor in PowerSaver.refresh() } }, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), s, .commonModes)
            source = s
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            Task { @MainActor in refresh() }
        }
        refresh()
    }

    private static func refresh() {
        let charger = LidMode.onCharger
        let save = !charger || ProcessInfo.processInfo.isLowPowerModeEnabled
        guard charger != onCharger || save != saving else { return }
        onCharger = charger; saving = save
        NotificationCenter.default.post(name: .powerChanged, object: nil)
    }
}

/// One set of Mac readings and one timer, shared by the desktop and the System tab.
/// Stops completely when neither can be seen, and slows down on battery.
@MainActor
final class StatsPulse {
    static let shared = StatsPulse()
    let stats = SystemStats()
    let memory = MemoryMonitor()
    let battery = BatteryMonitor()

    /// Set by the desktop planner: can any of the desktop be seen?
    var desktopVisible = false { didSet { if desktopVisible != oldValue { reschedule() } } }
    private var openWindows = 0
    private var timer: Timer?

    private init() {
        NotificationCenter.default.addObserver(forName: .powerChanged, object: nil, queue: .main) { _ in
            Task { @MainActor in StatsPulse.shared.reschedule() }
        }
    }

    func windowOpened() { openWindows += 1; reschedule() }
    func windowClosed() { openWindows = max(0, openWindows - 1); reschedule() }

    private func reschedule() {
        timer?.invalidate(); timer = nil
        guard desktopVisible || openWindows > 0 else { return }
        let every: TimeInterval = openWindows > 0 ? (PowerSaver.saving ? 3 : 1.5) : (PowerSaver.saving ? 10 : 3)
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: every, repeats: true) { _ in Task { @MainActor in StatsPulse.shared.tick() } }
        timer?.tolerance = every * 0.2
    }

    private func tick() {
        stats.update(listProcesses: openWindows > 0)   // only the System tab shows the process list
        memory.update()
        battery.update()
    }
}
