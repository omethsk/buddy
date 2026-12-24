import AppKit

/// Wallspace's lock-screen extension sometimes crashes, and macOS then keeps the dead renderer and shows the
/// default lock screen until the wallpaper is set again. When a new crash report appears, restart macOS's
/// wallpaper service so it loads Wallspace's lock screen again. Checks on wake, lock, unlock and every 2 minutes.
@MainActor
final class LockScreenWatchdog {
    static let shared = LockScreenWatchdog()
    private var timer: Timer?
    private let key = "lockWatchdogLastFix"
    private let reports = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")

    func start() {
        guard timer == nil else { return }
        let ws = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            ws.addObserver(forName: n, object: nil, queue: .main) { _ in Task { @MainActor in LockScreenWatchdog.shared.check() } }
        }
        let dn = DistributedNotificationCenter.default()
        for n in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            dn.addObserver(forName: .init(n), object: nil, queue: .main) { _ in Task { @MainActor in LockScreenWatchdog.shared.check() } }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { _ in Task { @MainActor in LockScreenWatchdog.shared.check() } }
        timer?.tolerance = 30
        check()
    }

    /// Newest Wallspace extension crash report, if any.
    var lastCrash: Date? {
        let files = (try? FileManager.default.contentsOfDirectory(at: reports, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("WallspaceWallpaperExtension") }
            .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
            .max()
    }

    func check() {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "wallspace.app").first != nil,
              let crash = lastCrash else { return }
        let fixed = UserDefaults.standard.object(forKey: key) as? Date ?? .distantPast
        guard crash > fixed else { return }
        UserDefaults.standard.set(Date(), forKey: key)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["WallpaperAgent"]   // launchd restarts it straight away and it reloads every wallpaper.
        try? p.run()
        NSLog("Buddy: Wallspace lock screen crashed at \(crash); restarted WallpaperAgent")
    }
}
