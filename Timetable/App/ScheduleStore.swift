import UserNotifications
import AppKit
import Foundation
import Observation
import ServiceManagement
import WidgetKit

@Observable
@MainActor
final class ScheduleStore {
    var schedule: Schedule
    var now = Date()
    var theme: Theme = Theme.load()
    /// Bumped on every look change so views that cache colours redraw.
    var themeRevision = 0
    var lastRemoved: RemovedItem?

    let assistant = Assistant()
    let screenTime = ScreenTimeTracker()
    let focus = FocusSession()
    let papers = PaperStore()
    let remote = RemoteServer()
    @ObservationIgnored var rhythm: DailyRhythm?
    @ObservationIgnored var awaySince: Date?
    var loadMessage: String?
    var lastError: String?
    var selectedBlockID: UUID?
    private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled

    @ObservationIgnored private let repository: ScheduleRepository
    @ObservationIgnored private let notifications: NotificationScheduler?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored var observers: [NSObjectProtocol] = []

    init(repository: ScheduleRepository = ScheduleRepository(), notifications: NotificationScheduler? = NotificationScheduler()) {
        self.repository = repository
        self.notifications = notifications
        let (s, result) = repository.load()
        schedule = s
        Theme.current = theme
        if case .recoveredFromCorruption(let backup) = result {
            loadMessage = "The schedule file was unreadable. Loaded the default week; the bad file was saved as \(backup.lastPathComponent)."
        }
    }

    func start() {
        // First run with the repeating week: this week's tasks become the template.
        if schedule.taskTemplate.isEmpty {
            let start = PlannerDay.weekStart(containing: now)
            let template = WeeklyTemplate.make(from: schedule.tasks, weekStart: start)
            if !template.isEmpty {
                schedule.taskTemplate = template
                schedule.plannedWeeks.append(PlannerDay.key(start))
                try? repository.save(schedule)
            }
        }
        fillUpcomingWeeks()
        screenTime.start(theme: { [weak self] in self?.theme ?? Theme.current })
        assistant.start(store: self)
        remote.attach(assistant)
        focus.store = self
        rhythm = DailyRhythm(store: self)
        startWakeCheckIn()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer?.tolerance = 5
        let refresh: (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: refresh))
        knownFileDate = repository.modificationDate
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reloadIfChangedOnDisk() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main, using: refresh))
        notifications?.onMarkDone = { [weak self] id in self?.setTaskDone(id: id) }
        Task {
            _ = await notifications?.requestAuthorization()
            await notifications?.reschedule(schedule: schedule)
        }
    }

    /// Local midnight may differ from the system's day change, so check on every tick too.
    /// Picks up edits made outside the app (ticking tasks in the widget).
    private func reloadIfChangedOnDisk() {
        guard let m = repository.modificationDate, let known = knownFileDate, m > known.addingTimeInterval(0.5) else { return }
        let fresh = repository.loadForReading()
        knownFileDate = m
        if fresh != schedule {
            schedule = fresh
            let s = schedule
            Task { await notifications?.reschedule(schedule: s) }
        }
    }
    @ObservationIgnored private var knownFileDate: Date?

    private func tick() {
        reloadIfChangedOnDisk()
        let cal = TimeZoneConfig.calendar
        let crossedMidnight = !cal.isDate(now, inSameDayAs: Date())
        // Only publish a new time when the minute changes, so views redraw once a minute, not every tick.
        if crossedMidnight || cal.component(.minute, from: now) != cal.component(.minute, from: Date()) { now = Date() }
        if crossedMidnight { refresh() }
        rhythm?.check()
    }

    /// Called on wake and at midnight.
    func refresh() {
        now = Date()
        fillUpcomingWeeks()
        scheduleWeeklySummary()
        let s = schedule
        Task { await notifications?.reschedule(schedule: s) }
        WidgetCenter.shared.reloadAllTimelines()
        assistant.catchUpJournal()
    }

    // MARK: Derived state

    var nowNext: NowNext { ScheduleEngine.nowNext(schedule: schedule, date: now) }
    var todayOccurrences: [Occurrence] { ScheduleEngine.occurrences(on: now, in: schedule) }
    var todayAllDay: [Block] { ScheduleEngine.allDayBlocks(on: now, in: schedule) }
    var todayWeekday: Int { TimeZoneConfig.calendar.component(.weekday, from: now) }
    var minuteOfDay: Int {
        let c = TimeZoneConfig.calendar.dateComponents([.hour, .minute], from: now)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
    var overlappingIDs: Set<UUID> { ScheduleEngine.overlappingIDs(in: schedule) }
    var overlapPairs: [(Block, Block)] { ScheduleEngine.overlaps(in: schedule) }
    var weeklyHours: [(Category, Double)] { ScheduleEngine.weeklyHours(in: schedule) }

    var menuBarTitle: String {
        let nn = nowNext
        if let cur = nn.primary { return "\(cur.block.title) · \(TimeFormat.remaining(cur.end.timeIntervalSince(now)))" }
        if let next = nn.next { return "Free · \(next.block.title) in \(TimeFormat.remaining(next.start.timeIntervalSince(now)))" }
        return "Buddy"
    }

    var menuBarSymbol: String { nowNext.primary?.block.category.symbol ?? "calendar" }

    func blocks(for weekday: Int) -> [Block] {
        schedule.blocks.filter { $0.weekday == weekday && !$0.isAllDay }.sorted { $0.start < $1.start }
    }
    func allDayBlocks(for weekday: Int) -> [Block] { schedule.blocks.filter { $0.weekday == weekday && $0.isAllDay } }
    func lanes(for weekday: Int) -> [UUID: (lane: Int, count: Int)] { ScheduleEngine.lanes(for: blocks(for: weekday)) }
    func block(id: UUID?) -> Block? { schedule.blocks.first { $0.id == id } }
    func isPast(_ o: Occurrence) -> Bool { o.end <= now }
    func isCurrent(_ o: Occurrence) -> Bool { nowNext.current.contains(o) }

    func validationError(for b: Block) -> String? {
        if b.title.trimmingCharacters(in: .whitespaces).isEmpty { return "Title is required." }
        if !b.isAllDay && b.end <= b.start { return "End time must be after start time." }
        if let f = b.activeFrom, let u = b.activeUntil, u < f { return "'Active until' is before 'active from'." }
        return nil
    }

    func overlapWarning(for b: Block) -> String? {
        let others = schedule.blocks.filter { b.overlaps($0) }
        guard !others.isEmpty else { return nil }
        return "Overlaps " + others.map { "\($0.title) (\(TimeFormat.clock($0.start))–\(TimeFormat.clock($0.end)))" }.joined(separator: ", ")
    }

    // MARK: Mutations

    func newBlock(weekday: Int? = nil) -> Block {
        let wd = weekday ?? todayWeekday
        let start = min(max((minuteOfDay / 30 + 1) * 30, 4 * 60 + 30), 22 * 60)
        return Block(weekday: wd, start: start, end: start + 60, title: "New block", category: .study)
    }

    @discardableResult
    func upsert(_ b: Block) -> Bool {
        guard validationError(for: b) == nil else { return false }
        if let i = schedule.blocks.firstIndex(where: { $0.id == b.id }) { schedule.blocks[i] = b } else { schedule.blocks.append(b) }
        selectedBlockID = b.id
        commit()
        return true
    }

    func delete(id: UUID) {
        schedule.blocks.removeAll { $0.id == id }
        if selectedBlockID == id { selectedBlockID = nil }
        commit()
    }

    @discardableResult
    func duplicate(id: UUID) -> Block? {
        guard var copy = block(id: id) else { return nil }
        copy.id = UUID()
        let len = copy.duration
        copy.start = min(copy.end, 24 * 60 - len)
        copy.end = copy.start + len
        copy.title += " (copy)"
        schedule.blocks.append(copy)
        selectedBlockID = copy.id
        commit()
        return copy
    }

    func copyDay(from source: Int, to targets: Set<Int>, replaceExisting: Bool) {
        let src = schedule.blocks.filter { $0.weekday == source }
        for t in targets where t != source {
            if replaceExisting { schedule.blocks.removeAll { $0.weekday == t } }
            schedule.blocks += src.map { var b = $0; b.id = UUID(); b.weekday = t; return b }
        }
        commit()
    }

    func replaceSchedule(_ s: Schedule) {
        schedule = s
        selectedBlockID = nil
        commit()
    }

    func resetToSeed() { replaceSchedule(SeedData.schedule()) }

    func commit() {
        do { try repository.save(schedule); knownFileDate = repository.modificationDate } catch { lastError = "Couldn't save: \(error.localizedDescription)" }
        let s = schedule
        Task { await notifications?.reschedule(schedule: s) }
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: Import / export

    func exportJSON() throws -> Data { try ScheduleCodec.encode(schedule) }
    func exportICS() -> Data { Data(ICSExporter.export(schedule, now: now).utf8) }

    func importJSON(_ data: Data) throws {
        let s = try ScheduleCodec.decode(data)
        let bad = ScheduleEngine.invalidBlocks(in: s)
        guard bad.isEmpty else {
            throw NSError(domain: "Timetable", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "\(bad.count) block(s) have an end time before their start time (e.g. \(bad[0].title))."])
        }
        replaceSchedule(s)
    }

    // MARK: Launch at login

    /// After the rename to Buddy.app, point "open at login" at the new copy (once).
    func migrateLoginItemAfterRename() {
        guard !UserDefaults.standard.bool(forKey: "loginItemRenamedToBuddy") else { return }
        UserDefaults.standard.set(true, forKey: "loginItemRenamedToBuddy")
        guard SMAppService.mainApp.status == .enabled else { return }
        try? SMAppService.mainApp.unregister()
        setLaunchAtLogin(true)
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            lastError = "Launch at login: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
