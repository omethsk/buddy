import AppKit
import CoreGraphics
import Observation
import UserNotifications

/// Measures active screen time: counts time while the screen is awake and unlocked and the
/// keyboard or mouse was used in the last two minutes, split by the app in front.
/// Sends a nudge when the daily limit is passed and when it's time for a break.
@Observable @MainActor
final class ScreenTimeTracker {
    private(set) var log = ScreenTimeLog()
    /// Minutes of unbroken use (resets after 5 idle minutes).
    private(set) var continuousSeconds: Double = 0

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var screenAvailable = true
    @ObservationIgnored private var lastSave = Date()
    @ObservationIgnored private var idleRun: Double = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private let fileURL = AppGroup.containerURL.appendingPathComponent("screentime.json")
    @ObservationIgnored private var themeProvider: () -> Theme = { Theme.current }

    private let tick: Double = 30
    private let idleCutoff: Double = 120

    init() {
        if let d = try? Data(contentsOf: fileURL), let l = try? JSONDecoder().decode(ScreenTimeLog.self, from: d) { log = l }
    }

    func start(theme: @escaping () -> Theme) {
        themeProvider = theme
        let ws = NSWorkspace.shared.notificationCenter
        let dn = DistributedNotificationCenter.default()
        let off: (Notification) -> Void = { [weak self] _ in Task { @MainActor in self?.screenAvailable = false; self?.continuousSeconds = 0 } }
        let on: (Notification) -> Void = { [weak self] _ in Task { @MainActor in self?.screenAvailable = true } }
        observers += [
            ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: off),
            ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: on),
            ws.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main, using: off),
            ws.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main, using: on),
            dn.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: off),
            dn.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main, using: on),
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.save() }
            },
        ]
        timer = Timer.scheduledTimer(withTimeInterval: tick, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
    }

    var todaySeconds: Double { log.seconds(on: Date()) }

    func hours(on date: Date) -> [Int: Double] {
        Dictionary(uniqueKeysWithValues: (log.days[PlannerDay.key(date)]?.hours ?? [:]).compactMap { k, v in Int(k).map { ($0, v) } })
    }

    func topApps(on date: Date, limit: Int = 4) -> [(String, Double)] {
        (log.days[PlannerDay.key(date)]?.apps ?? [:]).sorted { $0.value > $1.value }.prefix(limit).map { ($0.key, $0.value) }
    }

    private func sample() {
        let theme = themeProvider()
        guard theme.screenTimeOn else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard screenAvailable, idle < idleCutoff else {
            idleRun += tick
            if idleRun >= 300 { continuousSeconds = 0 }
            return
        }
        idleRun = 0
        let now = Date()
        let key = PlannerDay.key(now)
        let before = log.days[key]?.seconds ?? 0
        var day = log.days[key] ?? .init()
        day.seconds += tick
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Other"
        day.apps[app, default: 0] += tick
        let hour = String(TimeZoneConfig.calendar.component(.hour, from: now))
        day.hours = day.hours ?? [:]
        day.hours![hour, default: 0] += tick
        log.days[key] = day
        continuousSeconds += tick

        let limit = Double(theme.screenLimitMinutes) * 60
        // Cross the limit, then once more every extra hour.
        if before < limit, day.seconds >= limit {
            notify(id: "screen-limit-\(key)", title: "Screen time limit reached",
                   body: "You've been on your Mac for \(TimeFormat.hm(day.seconds)) today — your limit is \(TimeFormat.hm(limit)). Time to wind down.")
        } else if day.seconds > limit, Int((before - limit) / 3600) < Int((day.seconds - limit) / 3600) {
            notify(id: "screen-over-\(key)-\(Int((day.seconds - limit) / 3600))", title: "That's too much screen time",
                   body: "\(TimeFormat.hm(day.seconds)) today, \(TimeFormat.hm(day.seconds - limit)) over your limit.")
        }
        let breakSecs = Double(theme.breakMinutes) * 60
        if theme.breakMinutes > 0, continuousSeconds >= breakSecs {
            continuousSeconds = 0
            notify(id: "screen-break-\(Int(now.timeIntervalSince1970))", title: "Take a short break",
                   body: "You've been at the screen for \(theme.breakMinutes) minutes straight. Look away, stretch, grab some water.")
        }
        if now.timeIntervalSince(lastSave) > 120 { save() }
    }

    func save() {
        log.prune(now: Date())
        lastSave = Date()
        if let d = try? JSONEncoder().encode(log) { try? d.write(to: fileURL, options: .atomic) }
    }

    private func notify(id: String, title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        c.threadIdentifier = "screen-time"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }
}
