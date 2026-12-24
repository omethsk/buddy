import Foundation

/// What to ask about when the Mac comes back after being away: timed tasks whose time passed
/// while it was asleep or off, yesterday's unticked tasks (first wake of the day), and what's next.
struct WakeCheckIn: Equatable, Sendable {
    /// Unticked tasks whose reminder time fell while the Mac was away.
    var missed: [PlannerTask] = []
    /// Yesterday's unticked tasks, only on the first wake of a new day.
    var yesterday: [PlannerTask] = []
    /// Unticked tasks timed within the next two hours.
    var upcoming: [PlannerTask] = []
    /// Unticked tasks today with no time.
    var untimedLeft = 0
    /// Start and end minute used for each task above (its reminder, or its timetable block).
    var times: [UUID: Span] = [:]
    struct Span: Equatable, Sendable { let start: Int; let end: Int; init(_ t: (Int, Int)) { start = t.0; end = t.1 } }

    func label(_ t: PlannerTask) -> String {
        guard let s = times[t.id] else { return "" }
        return s.start == s.end ? TimeFormat.clock(s.start) : "\(TimeFormat.clock(s.start))–\(TimeFormat.clock(s.end))"
    }

    var isEmpty: Bool { missed.isEmpty && yesterday.isEmpty && upcoming.isEmpty }

    static let upcomingWindow = 120

    /// - Parameters:
    ///   - lastAwake: when the Mac was last known to be awake and in use.
    static func make(schedule: Schedule, lastAwake: Date, now: Date) -> WakeCheckIn {
        let cal = TimeZoneConfig.calendar
        let todayKey = PlannerDay.key(now)
        let today = cal.startOfDay(for: now)
        let nowMinute = cal.dateComponents([.hour, .minute], from: now).hour! * 60 + cal.dateComponents([.minute], from: now).minute!
        // A task's own time, or else the timetable block with the same title that day.
        func block(_ t: PlannerTask) -> Block? {
            guard let d = PlannerDay.date(t.day) else { return nil }
            let wd = cal.component(.weekday, from: d)
            return schedule.blocks.first { $0.weekday == wd && !$0.isAllDay && $0.title.caseInsensitiveCompare(t.title) == .orderedSame }
        }
        /// When it should have been done by: the reminder, or the end of its block.
        func dueMinute(_ t: PlannerTask) -> Int? { t.remindAt ?? block(t)?.end }
        /// When it begins: the reminder, or the start of its block.
        func startMinute(_ t: PlannerTask) -> Int? { t.remindAt ?? block(t)?.start }
        func at(_ t: PlannerTask) -> Date? {
            guard let m = dueMinute(t), let d = PlannerDay.date(t.day) else { return nil }
            return cal.date(byAdding: .minute, value: m, to: d)
        }
        let open = schedule.tasks.filter { !$0.done }
        var c = WakeCheckIn()
        c.missed = open.filter { t in
            guard let d = at(t) else { return false }
            return d > lastAwake && d <= now && now.timeIntervalSince(d) < 86400
        }.sorted { (at($0) ?? now) < (at($1) ?? now) }
        if !cal.isDate(lastAwake, inSameDayAs: now), let y = cal.date(byAdding: .day, value: -1, to: today) {
            let yKey = PlannerDay.key(y)
            let missedIDs = Set(c.missed.map(\.id))
            c.yesterday = open.filter { $0.day == yKey && !missedIDs.contains($0.id) }.sorted { $0.order < $1.order }
        }
        c.upcoming = open.filter { $0.day == todayKey && (startMinute($0).map { $0 > nowMinute && $0 <= nowMinute + upcomingWindow } ?? false) }
            .sorted { (startMinute($0) ?? 0) < (startMinute($1) ?? 0) }
        c.untimedLeft = open.filter { $0.day == todayKey && startMinute($0) == nil }.count
        for t in c.missed + c.upcoming { c.times[t.id] = Span((startMinute(t) ?? 0, dueMinute(t) ?? 0)) }
        return c
    }

    /// Text for the summary notification, or nil when there's nothing worth saying.
    var summary: (title: String, body: String)? {
        guard !isEmpty else { return nil }
        var parts: [String] = []
        if !missed.isEmpty {
            parts.append("While you were away: " + missed.prefix(3).map { "\($0.title) (\(label($0)))" }.joined(separator: ", ")
                         + (missed.count > 3 ? " +\(missed.count - 3) more" : "") + ". Tick off what you did.")
        }
        if !yesterday.isEmpty {
            parts.append("Yesterday \(yesterday.count) task\(yesterday.count == 1 ? " was" : "s were") left unticked: "
                         + yesterday.prefix(3).map(\.title).joined(separator: ", ") + ".")
        }
        if let next = upcoming.first {
            parts.append("Next: \(next.title) at \(TimeFormat.clock(times[next.id]?.start ?? 0))" + (upcoming.count > 1 ? " and \(upcoming.count - 1) more soon." : "."))
        }
        let title = missed.isEmpty && yesterday.isEmpty ? "Welcome back" : "Welcome back — check your ticks"
        return (title, parts.joined(separator: " "))
    }
}
