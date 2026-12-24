import AppKit
import ApplicationServices
import Observation
import UserNotifications

extension Notification.Name {
    /// Open the Buddy pop-up (e.g. after clicking the morning briefing notification).
    static let openBuddy = Notification.Name("openBuddy")
}

/// A timed focus block: "focus on Physics revision for 45 min".
@Observable @MainActor
final class FocusSession {
    private(set) var title: String?
    private(set) var end: Date?
    private(set) var started: Date?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored weak var store: ScheduleStore?

    var isActive: Bool { end != nil }

    func remaining(at now: Date = Date()) -> TimeInterval { max(0, (end ?? now).timeIntervalSince(now)) }

    func start(title: String, minutes: Int) {
        stopTimer()
        self.title = title
        started = Date()
        end = Date().addingTimeInterval(Double(max(1, min(minutes, 240))) * 60)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkFinished() }
        }
    }

    /// Ends early. Returns the minutes focused.
    @discardableResult
    func stop() -> Int {
        let mins = finish(completed: false)
        return mins
    }

    private func checkFinished() {
        guard let end, Date() >= end else { return }
        finish(completed: true)
    }

    @discardableResult
    private func finish(completed: Bool) -> Int {
        stopTimer()
        guard let title, let started else { return 0 }
        let minutes = Int((Date().timeIntervalSince(started) / 60).rounded())
        if minutes > 0 { FocusLog.append(FocusEntry(day: PlannerDay.key(Date()), title: title, minutes: minutes)) }
        var ticked = false
        if completed, let store {
            let today = store.tasks(on: store.now).filter { !$0.done }
            if let t = today.first(where: { $0.title.caseInsensitiveCompare(title) == .orderedSame })
                ?? today.first(where: { $0.title.localizedCaseInsensitiveContains(title) || title.localizedCaseInsensitiveContains($0.title) }) {
                store.setTaskDone(id: t.id)
                ticked = true
            }
        }
        if completed {
            Notify.send(id: "focus-done", title: "Focus done: \(title)", body: "\(minutes) minutes" + (ticked ? " · ticked off" : "") + ". Take a short break.")
            NSSound(named: "Glass")?.play()
        }
        self.title = nil; self.end = nil; self.started = nil
        return minutes
    }

    private func stopTimer() { timer?.invalidate(); timer = nil }
}

enum FocusLog {
    static var url: URL { AppGroup.containerURL.appendingPathComponent("focus-log.json") }
    static func all() -> [FocusEntry] { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([FocusEntry].self, from: $0) } ?? [] }
    static func append(_ e: FocusEntry) {
        var list = all()
        list.append(e)
        try? JSONEncoder().encode(list.suffix(2000)).write(to: url, options: .atomic)
    }
    /// "Physics revision 45m, Maths 30m" for a day.
    static func summary(day: String) -> String? {
        let today = all().filter { $0.day == day }
        guard !today.isEmpty else { return nil }
        let byTitle = Dictionary(today.map { ($0.title, $0.minutes) }, uniquingKeysWith: +)
        return byTitle.sorted { $0.value > $1.value }.map { "\($0.key) \(TimeFormat.hm(Double($0.value) * 60))" }.joined(separator: ", ")
    }
}

/// Past paper results, saved next to the planner data.
@Observable @MainActor
final class PaperStore {
    private(set) var scores: [PaperScore] = []
    @ObservationIgnored private var url: URL { AppGroup.containerURL.appendingPathComponent("papers.json") }

    init() { load() }

    func load() {
        scores = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([PaperScore].self, from: $0) } ?? []
    }

    func add(_ s: PaperScore) {
        scores.append(s)
        save()
    }

    func delete(_ id: UUID) {
        scores.removeAll { $0.id == id }
        save()
    }

    private func save() {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted]
        try? e.encode(scores).write(to: url, options: .atomic)
    }

    /// Short text for the assistant's prompt.
    var promptSummary: String? {
        let s = PaperStats.summary(scores)
        guard !s.isEmpty else { return nil }
        return s.map { r in
            "\(r.subject): recent \(r.recent.map { "\(Int($0))%" }.joined(separator: ", ")) (avg \(Int(r.average))%, \(r.trend >= 0 ? "+" : "")\(Int(r.trend)) pts)"
                + (r.weak.isEmpty ? "" : "; weak: " + r.weak.joined(separator: ", "))
        }.joined(separator: "\n")
    }
}

enum Notify {
    static func send(id: String, title: String, body: String, info: [String: Any] = [:], category: String? = nil) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        c.userInfo = info
        if let category { c.categoryIdentifier = category }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }
}

/// Morning briefing, evening wrap-up and nudges for tasks left undone. Checks once a minute and on wake.
@MainActor
final class DailyRhythm {
    private let store: ScheduleStore
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?

    private static let briefedKey = "rhythmBriefedDay"
    private static let wrappedKey = "rhythmWrappedDay"
    private static let nudgedKey = "rhythmNudged"

    init(store: ScheduleStore) {
        self.store = store
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // Give the network a moment for the weather.
            Task { @MainActor in try? await Task.sleep(for: .seconds(4)); self?.check() }
        }
        Task { @MainActor in try? await Task.sleep(for: .seconds(8)); self.check() }
    }

    private var minuteNow: Int {
        let c = TimeZoneConfig.calendar.dateComponents([.hour, .minute], from: Date())
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    func check() {
        let theme = store.theme
        let today = PlannerDay.key(Date())
        let ud = UserDefaults.standard
        let m = minuteNow
        if theme.morningBriefingOn, !theme.morningStartupOn, m >= 5 * 60, m < 13 * 60, ud.string(forKey: Self.briefedKey) != today {
            ud.set(today, forKey: Self.briefedKey)
            Task { await briefing() }
        }
        if theme.wrapUpOn, m >= theme.wrapUpMinute, ud.string(forKey: Self.wrappedKey) != today {
            ud.set(today, forKey: Self.wrappedKey)
            wrapUp()
        }
        if theme.nudgesOn { nudge(today: today) }
    }

    // MARK: Morning

    func briefing() async {
        let now = Date()
        let cal = TimeZoneConfig.calendar
        let fmt = Date.FormatStyle(timeZone: TimeZoneConfig.timeZone)
        func clock(_ d: Date) -> String { d.formatted(fmt.hour().minute()) }
        var lines: [String] = []

        let blocks = ScheduleEngine.occurrences(on: now, in: store.schedule).filter { !$0.block.isAllDay && $0.end > now }
        if !blocks.isEmpty {
            lines.append("📚 " + blocks.prefix(6).map { "\(clock($0.start)) \($0.block.title)" }.joined(separator: " · "))
        }
        let tasks = store.tasks(on: now).filter { !$0.done }
        lines.append(tasks.isEmpty ? "✅ No tasks planned today." : "📝 \(tasks.count) task\(tasks.count == 1 ? "" : "s"): " + tasks.prefix(6).map(\.title).joined(separator: ", ") + (tasks.count > 6 ? "…" : ""))
        if let w = await Self.weather(city: store.theme.weatherCity) { lines.append("🌤 \(store.theme.weatherCity): \(w)") }
        let bdays = store.schedule.birthdays.compactMap { BirthdayEngine.next($0, from: now) }.filter { $0.daysAway <= 7 }.sorted { $0.daysAway < $1.daysAway }
        if !bdays.isEmpty {
            lines.append("🎂 " + bdays.prefix(3).map { "\($0.birthday.person) \($0.daysAway == 0 ? "today" : $0.daysAway == 1 ? "tomorrow" : "in \($0.daysAway) days")" }.joined(separator: ", "))
        }
        let todayKey = PlannerDay.key(now)
        let weekAgo = PlannerDay.key(cal.date(byAdding: .day, value: -7, to: now)!)
        let leftovers = store.schedule.tasks.filter { !$0.done && $0.day < todayKey && $0.day >= weekAgo }
        var choices: [String] = []
        if !leftovers.isEmpty {
            lines.append("↩️ \(leftovers.count) left over from earlier: " + leftovers.prefix(4).map(\.title).joined(separator: ", ") + (leftovers.count > 4 ? "…" : ""))
            choices.append(Assistant.carryOverChoice)
        }
        let hour = cal.component(.hour, from: now)
        let greeting = hour < 12 ? "Good morning" : "Hi"
        store.assistant.say("\(greeting)! Here's your \(now.formatted(fmt.weekday(.wide))):\n" + lines.joined(separator: "\n"), choices: choices)
        Notify.send(id: "briefing-\(todayKey)", title: "\(greeting) — your day", body: lines.prefix(3).joined(separator: "\n"), info: ["openBuddy": true])
    }

    /// Current conditions from wttr.in, e.g. "Partly cloudy, +29°C, rain 40%".
    static func weather(city: String) async -> String? {
        let q = city.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        guard let url = URL(string: "https://wttr.in/\(q)?format=%C,+%t,+rain+%p&m") else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 8)
        r.setValue("curl/8", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
              let s = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty, s.count < 80, !s.lowercased().contains("unknown") else { return nil }
        return s
    }

    // MARK: Evening

    func wrapUp() {
        let now = Date()
        let left = store.tasks(on: now).filter { !$0.done }
        let done = store.tasks(on: now).filter(\.done)
        var text = "How did today go? "
        text += done.isEmpty ? "Nothing's ticked yet." : "You've ticked \(done.count)."
        if !left.isEmpty {
            text += " Still open: " + left.map(\.title).joined(separator: ", ") + ".\nTell me what you finished (e.g. “did gym and physics”) and I'll tick them."
        }
        if let f = FocusLog.summary(day: PlannerDay.key(now)) { text += "\nFocused today: \(f)." }
        store.assistant.say(text, choices: left.isEmpty ? [] : [Assistant.moveRestChoice])
        Notify.send(id: "wrapup-\(PlannerDay.key(now))", title: "Wrap up your day", body: left.isEmpty ? "Everything's done. Nice work!" : "\(left.count) task\(left.count == 1 ? "" : "s") still open. Tap to tick off what you did.", info: ["openBuddy": true])
    }

    // MARK: Nudges

    private func nudge(today: String) {
        let ud = UserDefaults.standard
        var nudged = Set((ud.stringArray(forKey: Self.nudgedKey) ?? []).filter { $0.hasPrefix(today) })
        let m = minuteNow
        let check = WakeCheckIn.make(schedule: store.schedule, lastAwake: Date().addingTimeInterval(-86400), now: Date())
        for t in store.tasks(on: Date()) where !t.done {
            let due = t.remindAt ?? check.times[t.id]?.end ?? blockEnd(for: t)
            guard let due, m >= due + 60, m < due + 240 else { continue }
            let key = "\(today)|\(t.id.uuidString)"
            guard !nudged.contains(key) else { continue }
            nudged.insert(key)
            Notify.send(id: "nudge-\(t.id.uuidString)", title: "Still to do: \(t.title)",
                        body: "It was due at \(TimeFormat.clock(due)). Done it? Tick it here, or snooze.",
                        info: ["taskID": t.id.uuidString], category: NotificationScheduler.taskCategory)
        }
        ud.set(Array(nudged), forKey: Self.nudgedKey)
    }

    /// End of the timetable block with the same title that day, if any.
    private func blockEnd(for t: PlannerTask) -> Int? {
        guard let d = PlannerDay.date(t.day) else { return nil }
        let wd = TimeZoneConfig.calendar.component(.weekday, from: d)
        return store.schedule.blocks.first { $0.weekday == wd && !$0.isAllDay && $0.title.caseInsensitiveCompare(t.title) == .orderedSame }?.end
    }
}

/// ⌃⌥T: selected text (in any app) becomes a task for today. ⌃⌥N: it's saved as a note in Buddy's memory.
@MainActor
enum QuickCapture {
    static func capture(asTask: Bool, store: ScheduleStore) async {
        guard let text = await selectedText(), !text.isEmpty else {
            Notify.send(id: "capture", title: "Nothing selected", body: "Select some text first, then press \(asTask ? "⌃⌥T" : "⌃⌥N").")
            return
        }
        if asTask {
            let title = String(text.split(whereSeparator: \.isNewline).first ?? "").trimmingCharacters(in: .whitespaces).prefix(120)
            store.addTask(String(title), on: store.now)
            Notify.send(id: "capture", title: "Added to today", body: String(title))
        } else {
            _ = store.assistant.vault.remember(String(text.prefix(2000)), in: "Captured", on: PlannerDay.key(store.now))
            Notify.send(id: "capture", title: "Saved to Buddy's memory", body: String(text.prefix(100)))
        }
    }

    /// The selection in the front app: read directly through Accessibility, or copied with ⌘C as a fallback
    /// (the clipboard is put back afterwards).
    static func selectedText() async -> String? {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        if AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success, let el = focused {
            var sel: CFTypeRef?
            if AXUIElementCopyAttributeValue(el as! AXUIElement, kAXSelectedTextAttribute as CFString, &sel) == .success,
               let s = (sel as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return s }
        }
        let pb = NSPasteboard.general
        let before = pb.changeCount
        let saved = pb.pasteboardItems?.map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        } ?? []
        // The capture shortcut's own keys may still be held; wait for them to come up before pressing ⌘C.
        try? await Task.sleep(for: .milliseconds(250))
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: down)
            e?.flags = .maskCommand
            e?.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(for: .milliseconds(300))
        guard pb.changeCount != before else { return nil }
        let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        pb.clearContents()
        if !saved.isEmpty { pb.writeObjects(saved) }
        return text
    }
}
