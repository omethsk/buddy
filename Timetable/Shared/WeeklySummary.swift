import Foundation

/// Screen time recorded per day: seconds in total and per app.
struct ScreenTimeLog: Codable, Equatable, Sendable {
    struct Day: Codable, Equatable, Sendable {
        var seconds: Double = 0
        var apps: [String: Double] = [:]
        /// Active seconds per hour of the day ("0"…"23"); nil in logs from older versions.
        var hours: [String: Double]? = nil
    }
    /// Keyed by "yyyy-MM-dd" (local time).
    var days: [String: Day] = [:]

    func seconds(on date: Date) -> Double { days[PlannerDay.key(date)]?.seconds ?? 0 }

    /// Drops days older than `keepDays`.
    mutating func prune(now: Date, keepDays: Int = 60) {
        guard let cutoff = TimeZoneConfig.calendar.date(byAdding: .day, value: -keepDays, to: now) else { return }
        let key = PlannerDay.key(cutoff)
        days = days.filter { $0.key >= key }
    }
}

/// How a day's screen time compares with the user's limit.
enum ScreenTimeLevel: Equatable, Sendable {
    case healthy, high, over

    init(seconds: Double, limitMinutes: Int) {
        let limit = Double(max(1, limitMinutes)) * 60
        self = seconds > limit ? .over : seconds >= limit * 0.8 ? .high : .healthy
    }

    var label: String {
        switch self {
        case .healthy: "Healthy"
        case .high: "Getting high"
        case .over: "Too much"
        }
    }
}

/// A week at a glance: task completion, planned hours and screen time.
struct WeeklySummary: Equatable, Sendable {
    struct DayStat: Equatable, Sendable {
        let date: Date
        let done: Int
        let total: Int
        let screenSeconds: Double
        var progress: Double? { total == 0 ? nil : Double(done) / Double(total) }
    }

    let weekStart: Date
    let days: [DayStat]
    let done: Int
    let total: Int
    /// Completion of the week before, for comparison.
    let previousProgress: Double?
    /// Tasks left unticked most often this week (title, times missed), past days only.
    let mostMissed: [(String, Int)]
    /// Planned hours from the timetable, biggest first.
    let plannedHours: [(Category, Double)]
    let screenSeconds: Double
    let screenDaysCounted: Int
    let daysOverLimit: Int
    /// Days in a row (ending yesterday or today) with every task done.
    let streak: Int

    var progress: Double? { total == 0 ? nil : Double(done) / Double(total) }
    var screenDailyAverage: Double { screenDaysCounted == 0 ? 0 : screenSeconds / Double(screenDaysCounted) }
    var bestDay: DayStat? { days.filter { ($0.progress ?? 0) > 0 }.max { ($0.progress ?? 0) < ($1.progress ?? 0) } }

    static func == (a: WeeklySummary, b: WeeklySummary) -> Bool {
        a.weekStart == b.weekStart && a.days == b.days && a.done == b.done && a.total == b.total
            && a.previousProgress == b.previousProgress && a.screenSeconds == b.screenSeconds && a.streak == b.streak
            && a.mostMissed.map(\.0) == b.mostMissed.map(\.0) && a.mostMissed.map(\.1) == b.mostMissed.map(\.1)
    }

    static func make(schedule: Schedule, screen: ScreenTimeLog, weekContaining date: Date, now: Date,
                     limitMinutes: Int) -> WeeklySummary {
        let cal = TimeZoneConfig.calendar
        let week = PlannerDay.weekDays(containing: date)
        let todayKey = PlannerDay.key(now)
        func tasks(_ d: Date) -> [PlannerTask] { let k = PlannerDay.key(d); return schedule.tasks.filter { $0.day == k } }

        let stats = week.map { d -> DayStat in
            let t = tasks(d)
            return DayStat(date: d, done: t.filter(\.done).count, total: t.count, screenSeconds: screen.seconds(on: d))
        }
        let prevWeek = PlannerDay.weekDays(containing: cal.date(byAdding: .day, value: -7, to: week[0])!)
        let prevTasks = prevWeek.flatMap(tasks)
        let previous = prevTasks.isEmpty ? nil : Double(prevTasks.filter(\.done).count) / Double(prevTasks.count)

        var missed: [String: Int] = [:]
        for d in week where PlannerDay.key(d) < todayKey {
            for t in tasks(d) where !t.done { missed[t.title, default: 0] += 1 }
        }
        let mostMissed = missed.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(3).map { ($0.key, $0.value) }

        let counted = stats.filter { PlannerDay.key($0.date) <= todayKey && $0.screenSeconds > 0 }
        let overLimit = counted.filter { ScreenTimeLevel(seconds: $0.screenSeconds, limitMinutes: limitMinutes) == .over }.count

        // Streak of fully-done days, counting back from today (today only counts once it's complete).
        var streak = 0
        var day = cal.startOfDay(for: now)
        let todayTasks = tasks(day)
        if todayTasks.isEmpty || todayTasks.contains(where: { !$0.done }) { day = cal.date(byAdding: .day, value: -1, to: day)! }
        while true {
            let t = tasks(day)
            guard !t.isEmpty, t.allSatisfy(\.done) else { break }
            streak += 1
            day = cal.date(byAdding: .day, value: -1, to: day)!
        }

        let hours = Category.allCases.compactMap { c -> (Category, Double)? in
            let mins = schedule.blocks.filter { $0.category == c && !$0.isAllDay }.reduce(0) { $0 + ($1.end - $1.start) }
            return mins > 0 ? (c, Double(mins) / 60) : nil
        }.sorted { $0.1 > $1.1 }

        return WeeklySummary(weekStart: week[0], days: stats,
                             done: stats.reduce(0) { $0 + $1.done }, total: stats.reduce(0) { $0 + $1.total },
                             previousProgress: previous, mostMissed: mostMissed, plannedHours: hours,
                             screenSeconds: counted.reduce(0) { $0 + $1.screenSeconds }, screenDaysCounted: counted.count,
                             daysOverLimit: overLimit, streak: streak)
    }

    /// One-paragraph text for the Sunday notification.
    var notificationBody: String {
        var parts: [String] = []
        if let p = progress {
            var s = "\(done)/\(total) tasks done (\(Int((p * 100).rounded()))%)"
            if let prev = previousProgress {
                let diff = Int(((p - prev) * 100).rounded())
                s += diff == 0 ? ", same as last week" : diff > 0 ? ", up \(diff)% on last week" : ", down \(-diff)% on last week"
            }
            parts.append(s)
        }
        if screenDaysCounted > 0 {
            parts.append("screen time \(TimeFormat.hm(screenDailyAverage)) a day" + (daysOverLimit > 0 ? ", over your limit on \(daysOverLimit) day\(daysOverLimit == 1 ? "" : "s")" : ""))
        }
        if let m = mostMissed.first { parts.append("most missed: \(m.0)") }
        return parts.isEmpty ? "No tasks or screen time recorded this week." : parts.joined(separator: " · ").prefix(1).uppercased() + parts.joined(separator: " · ").dropFirst()
    }
}

extension TimeFormat {
    /// 5400 → "1h 30m", 900 → "15m".
    static func hm(_ seconds: Double) -> String {
        let m = Int(seconds / 60)
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }
}
