import AppKit
import Foundation
import WidgetKit

/// Something just removed, so it can be undone from the toast.
struct RemovedItem: Equatable, Identifiable {
    var id = UUID()
    var label: String
    var blocks: [Block] = []
    var tasks: [PlannerTask] = []
    var birthdays: [Birthday] = []
}

/// Tasks, birthdays, look, wake check-in and the other features built on top of the timetable.
extension ScheduleStore {

    // MARK: Theme

    func updateTheme(_ t: Theme) {
        guard t != theme else { return }
        theme = t
        Theme.current = t
        try? t.save()
        themeRevision += 1
        WidgetCenter.shared.reloadAllTimelines()
    }

    func resetTheme() {
        var t = Theme()
        // Keep the assistant and behaviour settings; only the look resets.
        let old = theme
        t.assistantOn = old.assistantOn; t.assistantServer = old.assistantServer; t.assistantModel = old.assistantModel
        t.desktopPlanner = old.desktopPlanner; t.screenTimeOn = old.screenTimeOn; t.wakeCheckInOn = old.wakeCheckInOn
        updateTheme(t)
    }

    // MARK: Planner tasks

    func tasks(on date: Date) -> [PlannerTask] {
        let key = PlannerDay.key(date)
        return schedule.tasks.filter { $0.day == key }.sorted { ($0.order, $0.title) < ($1.order, $1.title) }
    }

    func addTask(_ title: String, on date: Date, category: Category? = nil, remindAt: Int? = nil) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let (clean, minute) = QuickEntryParser.splitTaskTime(t)
        let order = (tasks(on: date).map(\.order).max() ?? -1) + 1
        schedule.tasks.append(PlannerTask(title: clean.isEmpty ? t : clean, day: PlannerDay.key(date),
                                          category: category ?? QuickEntryParser.guessCategoryIfObvious(clean),
                                          order: order, remindAt: remindAt ?? minute))
        commit()
    }

    func updateTask(_ t: PlannerTask) {
        guard let i = schedule.tasks.firstIndex(where: { $0.id == t.id }) else { return }
        schedule.tasks[i] = t
        commit()
    }

    func toggleTask(id: UUID) {
        guard let i = schedule.tasks.firstIndex(where: { $0.id == id }) else { return }
        schedule.tasks[i].done.toggle()
        commit()
    }

    func setTaskDone(id: UUID) {
        guard let i = schedule.tasks.firstIndex(where: { $0.id == id }), !schedule.tasks[i].done else { return }
        schedule.tasks[i].done = true
        commit()
    }

    func moveTask(id: UUID, to date: Date) {
        guard let i = schedule.tasks.firstIndex(where: { $0.id == id }) else { return }
        let key = PlannerDay.key(date)
        guard schedule.tasks[i].day != key else { return }
        schedule.tasks[i].day = key
        schedule.tasks[i].order = (tasks(on: date).map(\.order).max() ?? -1) + 1
        commit()
    }

    func deleteTasks(ids: Set<UUID>) {
        let gone = schedule.tasks.filter { ids.contains($0.id) }
        guard !gone.isEmpty else { return }
        schedule.tasks.removeAll { ids.contains($0.id) }
        lastRemoved = RemovedItem(label: gone.count == 1 ? "“\(gone[0].title)”" : "\(gone.count) tasks", tasks: gone)
        commit()
    }

    /// Moves every unfinished task from before `date` onto `date`. Returns how many moved.
    @discardableResult
    func carryOverUnfinished(to date: Date) -> Int {
        let key = PlannerDay.key(date)
        var n = 0
        for i in schedule.tasks.indices where !schedule.tasks[i].done && schedule.tasks[i].day < key {
            schedule.tasks[i].day = key; n += 1
        }
        if n > 0 { commit() }
        return n
    }

    /// Adds today's timetable blocks as tasks for `date`, skipping ones already there. Returns how many were added.
    @discardableResult
    func importTimetable(into date: Date) -> Int {
        let existing = Set(tasks(on: date).map { $0.title.lowercased() })
        let occ = ScheduleEngine.occurrences(on: date, in: schedule)
        var order = (tasks(on: date).map(\.order).max() ?? -1) + 1
        var n = 0
        for o in occ where !existing.contains(o.block.title.lowercased()) {
            schedule.tasks.append(PlannerTask(title: o.block.title, day: PlannerDay.key(date), category: o.block.category,
                                              order: order, remindAt: o.block.start))
            order += 1; n += 1
        }
        if n > 0 { commit() }
        return n
    }

    // MARK: Repeating week

    func makeTemplate(fromWeekContaining date: Date) {
        let start = PlannerDay.weekStart(containing: date)
        schedule.taskTemplate = WeeklyTemplate.make(from: schedule.tasks, weekStart: start)
        let key = PlannerDay.key(start)
        if !schedule.plannedWeeks.contains(key) { schedule.plannedWeeks.append(key) }
        commit()
    }

    func ensureWeek(containing date: Date) {
        if WeeklyTemplate.fill(&schedule, weekContaining: date, today: now) { commit() }
    }

    func fillUpcomingWeeks() {
        var changed = false
        for offset in 0...1 {
            let d = PlannerDay.weekStart(containing: now, offset: offset)
            if WeeklyTemplate.fill(&schedule, weekContaining: d, today: now) { changed = true }
        }
        if changed { commit() }
    }

    /// Stops a task repeating: removes it from the template and from today onwards. Returns how many were removed, or nil if none matched.
    func removeRepeating(title: String) -> Int? {
        let lower = title.lowercased()
        let match: (String) -> Bool = { $0.lowercased() == lower || $0.lowercased().contains(lower) }
        let before = schedule.taskTemplate.count
        schedule.taskTemplate.removeAll { match($0.title) }
        let todayKey = PlannerDay.key(now)
        let gone = schedule.tasks.filter { match($0.title) && $0.day >= todayKey && !$0.done }
        schedule.tasks.removeAll { t in gone.contains { $0.id == t.id } }
        guard before != schedule.taskTemplate.count || !gone.isEmpty else { return nil }
        commit()
        return gone.count
    }

    // MARK: Birthdays

    var upcomingBirthdays: [BirthdayOccurrence] { BirthdayEngine.upcoming(schedule.birthdays, from: now, withinDays: 60) }
    var birthdaysToday: [BirthdayOccurrence] { BirthdayEngine.today(schedule.birthdays, date: now) }

    func birthdayValidationError(_ b: Birthday) -> String? {
        if b.name.trimmingCharacters(in: .whitespaces).isEmpty { return "Name is required." }
        if !b.isValid { return "That date doesn't exist." }
        return nil
    }

    @discardableResult
    func upsertBirthday(_ b: Birthday) -> Bool {
        guard birthdayValidationError(b) == nil else { return false }
        if let i = schedule.birthdays.firstIndex(where: { $0.id == b.id }) { schedule.birthdays[i] = b } else { schedule.birthdays.append(b) }
        commit()
        return true
    }

    func deleteBirthday(id: UUID) {
        guard let b = schedule.birthdays.first(where: { $0.id == id }) else { return }
        schedule.birthdays.removeAll { $0.id == id }
        lastRemoved = RemovedItem(label: "\(b.name)'s birthday", birthdays: [b])
        commit()
    }

    // MARK: Quick add (Manage tab)

    /// Adds what the quick-entry line parsed. Returns a short confirmation.
    func add(_ entry: QuickEntry) -> String {
        switch entry {
        case .blocks(let blocks):
            schedule.blocks += blocks
            selectedBlockID = blocks.first?.id
            commit()
            return blocks.count == 1 ? "Added \(blocks[0].title)" : "Added \(blocks.count) blocks"
        case .birthday(let b):
            schedule.birthdays.append(b)
            commit()
            return "Added \(b.name)'s birthday"
        }
    }

    func delete(ids: Set<UUID>) {
        let gone = schedule.blocks.filter { ids.contains($0.id) }
        guard !gone.isEmpty else { return }
        schedule.blocks.removeAll { ids.contains($0.id) }
        if let s = selectedBlockID, ids.contains(s) { selectedBlockID = nil }
        lastRemoved = RemovedItem(label: gone.count == 1 ? gone[0].title : "\(gone.count) blocks", blocks: gone)
        commit()
    }

    // MARK: Undo

    func undoRemove() {
        guard let r = lastRemoved else { return }
        schedule.blocks += r.blocks
        schedule.tasks += r.tasks
        schedule.birthdays += r.birthdays
        lastRemoved = nil
        commit()
    }

    func dismissUndo() { lastRemoved = nil }

    // MARK: Weekly summary

    func weeklySummary(containing date: Date) -> WeeklySummary {
        WeeklySummary.make(schedule: schedule, screen: screenTime.log, weekContaining: date, now: now,
                           limitMinutes: theme.screenLimitMinutes)
    }

    /// Sunday evening: a notification with how the week went.
    func scheduleWeeklySummary() {
        guard theme.weeklySummaryOn else { return }
        let cal = TimeZoneConfig.calendar
        guard cal.component(.weekday, from: now) == 1, cal.component(.hour, from: now) >= 20 else { return }
        let key = "weeklySummarySent-" + PlannerDay.key(now)
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let s = weeklySummary(containing: now)
        Notify.send(id: key, title: "Your week", body: s.notificationBody)
    }

    // MARK: Coming back to the Mac

    /// Notes when you leave (screen sleeps, locks, lid closes) and greets you when you're back after a while.
    func startWakeCheckIn() {
        let ws = NSWorkspace.shared.notificationCenter
        let dist = DistributedNotificationCenter.default()
        let gone: (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.awaySince == nil { self.awaySince = Date() }
                WelcomeBack.shared.prepare(store: self)
            }
        }
        let back: (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in
                // A moment for the screen to come on and unlock to finish.
                try? await Task.sleep(for: .milliseconds(400))
                self?.cameBack()
            }
        }
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: gone))
        observers.append(ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: gone))
        observers.append(dist.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: gone))
        observers.append(dist.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main, using: back))
        WelcomeBack.shared.prepare()
    }

    private func cameBack() {
        guard let since = awaySince else { return }
        awaySince = nil
        let away = Date().timeIntervalSince(since)
        now = Date()
        refresh()
        let today = PlannerDay.key(Date())
        if theme.morningStartupOn, TimeZoneConfig.calendar.component(.hour, from: Date()) >= 4,
           UserDefaults.standard.string(forKey: "startupDay") != today {
            morningStartup(since: since)
            return
        }
        guard theme.wakeCheckInOn, away >= 60 else { return }
        Task {
            // Messages that came in while you were away (WhatsApp, Gmail, Instagram, Telegram).
            let messages = await Task.detached { MessageDigest.since(since) }.value
            // Greet after the usual time away, or sooner if something came in.
            guard away >= TimeInterval(theme.wakeAwayMinutes * 60) || !messages.isEmpty else { return }
            checkIn(away: away, since: since, messages: messages)
        }
    }

    /// First open of the day: weather, classes, tasks and overnight messages, read out, plus yesterday's usual apps.
    func morningStartup(since: Date) {
        UserDefaults.standard.set(PlannerDay.key(Date()), forKey: "startupDay")
        now = Date()
        refresh()
        Task {
            async let msgs = Task.detached { MessageDigest.since(since) }.value
            async let weather = DailyRhythm.weather(city: theme.weatherCity)
            let fmt = Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).hour().minute()
            var lines: [String] = []
            if let w = await weather { lines.append("Weather in \(theme.weatherCity): \(w.replacingOccurrences(of: "+", with: "")).") }
            let blocks = ScheduleEngine.occurrences(on: now, in: schedule).filter { !$0.block.isAllDay && $0.end > now }
            if !blocks.isEmpty {
                let names = blocks.prefix(3).map { "\($0.block.title) at \($0.start.formatted(fmt))" }
                lines.append("On today: " + MessageDigest.list(names) + (blocks.count > 3 ? ", and \(blocks.count - 3) more" : "") + ".")
            }
            let open = tasks(on: now).filter { !$0.done }
            lines.append(open.isEmpty ? "No tasks planned yet." : "\(open.count) task\(open.count == 1 ? "" : "s") on the list" + (open.count <= 3 ? ": " + MessageDigest.list(open.map(\.title)) : "") + ".")
            if theme.startupOpenApps {
                let yesterday = TimeZoneConfig.calendar.date(byAdding: .day, value: -1, to: now)!
                let skip: Set<String> = ["Timetable", "Buddy", "Finder", "loginwindow", "System Settings", "Terminal"]
                let apps = screenTime.topApps(on: yesterday, limit: 6).map(\.0).filter { !skip.contains($0) }.prefix(3)
                for a in apps { _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/open"), arguments: ["-g", "-a", a]) }
                if !apps.isEmpty { lines.append("I've opened " + MessageDigest.list(Array(apps)) + " for you.") }
            }
            let messages = await msgs
            let c = WakeCheckIn.make(schedule: schedule, lastAwake: since, now: now)
            WelcomeBack.shared.show(c, away: Date().timeIntervalSince(since), store: self, messages: messages, briefing: lines)
        }
    }

    func checkIn(away: TimeInterval, since: Date, messages: MessageDigest.Summary = .init()) {
        let c = WakeCheckIn.make(schedule: schedule, lastAwake: since, now: now)
        WelcomeBack.shared.show(c, away: away, store: self, messages: messages)
    }
}
