import Foundation

/// A to-do on a specific calendar day (unlike a `Block`, which repeats weekly).
struct PlannerTask: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var title: String
    /// "yyyy-MM-dd" in local time.
    var day: String
    var done = false
    var category: Category?
    /// Order within the day.
    var order = 0
    /// Minute of day to remind at, or nil for no reminder.
    var remindAt: Int?
}

/// One task in the repeating week.
struct TemplateTask: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var title: String
    /// Calendar weekday, 1 = Sunday … 7 = Saturday.
    var weekday: Int
    var category: Category?
    var order = 0
    var remindAt: Int?
}

enum WeeklyTemplate {
    /// Template built from the tasks of the week starting on `weekStart` (done state dropped).
    static func make(from tasks: [PlannerTask], weekStart: Date) -> [TemplateTask] {
        let cal = TimeZoneConfig.calendar
        let keys = Set(PlannerDay.weekDays(containing: weekStart).map(PlannerDay.key))
        return tasks.filter { keys.contains($0.day) }.compactMap { t in
            guard let d = PlannerDay.date(t.day) else { return nil }
            return TemplateTask(title: t.title, weekday: cal.component(.weekday, from: d), category: t.category, order: t.order, remindAt: t.remindAt)
        }
    }

    /// Fills the week containing `date` from the template, once. Returns true if anything changed.
    /// Weeks before `today`'s week are never filled.
    @discardableResult
    static func fill(_ schedule: inout Schedule, weekContaining date: Date, today: Date) -> Bool {
        let start = PlannerDay.weekStart(containing: date)
        let key = PlannerDay.key(start)
        guard !schedule.taskTemplate.isEmpty, !schedule.plannedWeeks.contains(key),
              start >= PlannerDay.weekStart(containing: today) else { return false }
        let cal = TimeZoneConfig.calendar
        let existing = Set(schedule.tasks.map { "\($0.day)|\($0.title.lowercased())" })
        for day in PlannerDay.weekDays(containing: start) {
            let wd = cal.component(.weekday, from: day)
            let dayKey = PlannerDay.key(day)
            for t in schedule.taskTemplate where t.weekday == wd && !existing.contains("\(dayKey)|\(t.title.lowercased())") {
                schedule.tasks.append(PlannerTask(title: t.title, day: dayKey, category: t.category, order: t.order, remindAt: t.remindAt))
            }
        }
        schedule.plannedWeeks.append(key)
        return true
    }
}

struct TaskReminder: Hashable, Sendable {
    enum Kind: Hashable, Sendable { case task(UUID), summary, nudge }
    let id: String
    let fire: Date
    let kind: Kind
    let title: String
    let body: String
}

enum TaskReminderPlanner {
    /// Reminders for undone tasks with a time, a morning summary and an evening nudge, inside the window.
    static func plan(tasks: [PlannerTask], now: Date, windowHours: Int = 48,
                     summaryMinute: Int? = 7 * 60, nudgeMinute: Int? = 21 * 60, limit: Int = 20) -> [TaskReminder] {
        let cal = TimeZoneConfig.calendar
        let end = now.addingTimeInterval(TimeInterval(windowHours * 3600))
        let today = cal.startOfDay(for: now)
        var out: [TaskReminder] = []
        for offset in 0...(windowHours / 24 + 1) {
            let day = cal.date(byAdding: .day, value: offset, to: today)!
            let key = PlannerDay.key(day)
            let dayTasks = tasks.filter { $0.day == key }.sorted { $0.order < $1.order }
            let open = dayTasks.filter { !$0.done }
            func at(_ m: Int) -> Date { day.addingTimeInterval(TimeInterval(m * 60)) }
            func inWindow(_ d: Date) -> Bool { d > now && d <= end }

            for t in open {
                guard let m = t.remindAt, inWindow(at(m)) else { continue }
                out.append(TaskReminder(id: "task-\(t.id.uuidString)-\(key)", fire: at(m), kind: .task(t.id),
                                        title: "☑️ \(t.title)", body: "Planner · \(TimeFormat.clock(m))"))
            }
            if let m = summaryMinute, !open.isEmpty, inWindow(at(m)) {
                let list = open.prefix(4).map(\.title).joined(separator: ", ")
                out.append(TaskReminder(id: "task-summary-\(key)", fire: at(m), kind: .summary,
                                        title: "📋 \(open.count) task\(open.count == 1 ? "" : "s") today",
                                        body: list + (open.count > 4 ? " +\(open.count - 4) more" : "")))
            }
            if let m = nudgeMinute, !open.isEmpty, inWindow(at(m)) {
                let done = dayTasks.count - open.count
                out.append(TaskReminder(id: "task-nudge-\(key)", fire: at(m), kind: .nudge,
                                        title: "⏳ \(open.count) left today",
                                        body: "\(done)/\(dayTasks.count) done · \(open.prefix(3).map(\.title).joined(separator: ", "))"))
            }
        }
        return Array(out.sorted { $0.fire < $1.fire }.prefix(limit))
    }
}

enum PlannerDay {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = TimeZoneConfig.calendar
        f.timeZone = TimeZoneConfig.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func key(_ date: Date) -> String { formatter.string(from: date) }
    static func date(_ key: String) -> Date? { formatter.date(from: key) }

    /// Monday of the week containing `date`, shifted by `offset` weeks.
    static func weekStart(containing date: Date, offset: Int = 0) -> Date {
        let cal = TimeZoneConfig.calendar
        let day = cal.startOfDay(for: date)
        let wd = cal.component(.weekday, from: day)
        let back = (wd + 5) % 7
        let monday = cal.date(byAdding: .day, value: -back, to: day)!
        return cal.date(byAdding: .day, value: offset * 7, to: monday)!
    }

    static func weekDays(containing date: Date, offset: Int = 0) -> [Date] {
        let start = weekStart(containing: date, offset: offset)
        return (0..<7).map { TimeZoneConfig.calendar.date(byAdding: .day, value: $0, to: start)! }
    }

    /// Fraction done, or nil when there are no tasks.
    static func progress(_ tasks: [PlannerTask]) -> Double? {
        tasks.isEmpty ? nil : Double(tasks.filter(\.done).count) / Double(tasks.count)
    }
}
