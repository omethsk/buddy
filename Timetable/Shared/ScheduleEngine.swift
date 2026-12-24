import Foundation

/// A block placed on a concrete date.
struct Occurrence: Hashable, Identifiable, Sendable {
    let block: Block
    let start: Date
    let end: Date
    var id: String { "\(block.id.uuidString)-\(Int(start.timeIntervalSince1970))" }
}

struct NowNext: Equatable, Sendable {
    /// Blocks in progress right now (more than one when blocks overlap), latest start first.
    var current: [Occurrence]
    /// Upcoming blocks in start order (may roll over into following days).
    var upcoming: [Occurrence]

    var primary: Occurrence? { current.first }
    var next: Occurrence? { upcoming.first }
}

/// Pure schedule logic. Everything here is a function of (schedule, date).
enum ScheduleEngine {
    static var calendar: Calendar { TimeZoneConfig.calendar }

    static func isActive(_ block: Block, on day: Date, calendar: Calendar = calendar) -> Bool {
        let dayStart = calendar.startOfDay(for: day)
        if let from = block.activeFrom, dayStart < calendar.startOfDay(for: from) { return false }
        if let until = block.activeUntil, dayStart > calendar.startOfDay(for: until) { return false }
        return calendar.component(.weekday, from: day) == block.weekday
    }

    /// Timed blocks on the date's weekday that are active that day, sorted by start.
    static func blocks(on day: Date, in schedule: Schedule, calendar: Calendar = calendar) -> [Block] {
        schedule.blocks
            .filter { !$0.isAllDay && $0.isValid && isActive($0, on: day, calendar: calendar) }
            .sorted { ($0.start, $0.end, $0.title) < ($1.start, $1.end, $1.title) }
    }

    static func allDayBlocks(on day: Date, in schedule: Schedule, calendar: Calendar = calendar) -> [Block] {
        schedule.blocks.filter { $0.isAllDay && isActive($0, on: day, calendar: calendar) }
    }

    static func occurrences(on day: Date, in schedule: Schedule, calendar: Calendar = calendar) -> [Occurrence] {
        let dayStart = calendar.startOfDay(for: day)
        return blocks(on: day, in: schedule, calendar: calendar).map {
            Occurrence(block: $0,
                       start: dayStart.addingTimeInterval(TimeInterval($0.start * 60)),
                       end: dayStart.addingTimeInterval(TimeInterval($0.end * 60)))
        }
    }

    /// All occurrences that start inside [from, to).
    static func occurrences(from: Date, to: Date, in schedule: Schedule, calendar: Calendar = calendar) -> [Occurrence] {
        var result: [Occurrence] = []
        var day = calendar.startOfDay(for: from)
        while day < to {
            result += occurrences(on: day, in: schedule, calendar: calendar).filter { $0.start >= from && $0.start < to }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result
    }

    static func nowNext(schedule: Schedule, date: Date, upcomingLimit: Int = 8, calendar: Calendar = calendar) -> NowNext {
        let today = occurrences(on: date, in: schedule, calendar: calendar)
        let current = today
            .filter { $0.start <= date && date < $0.end }
            .sorted { $0.start > $1.start }

        var upcoming: [Occurrence] = []
        var day = calendar.startOfDay(for: date)
        // Look ahead up to a week so empty days and midnight are handled.
        for _ in 0..<8 where upcoming.count < upcomingLimit {
            upcoming += occurrences(on: day, in: schedule, calendar: calendar).filter { $0.start > date }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return NowNext(current: current, upcoming: Array(upcoming.prefix(upcomingLimit)))
    }

    /// Pairs of block IDs that overlap on the same weekday.
    static func overlaps(in schedule: Schedule) -> [(Block, Block)] {
        var pairs: [(Block, Block)] = []
        let timed = schedule.blocks.filter { !$0.isAllDay }
        for i in timed.indices {
            for j in timed.indices where j > i && timed[i].overlaps(timed[j]) {
                pairs.append((timed[i], timed[j]))
            }
        }
        return pairs
    }

    static func overlappingIDs(in schedule: Schedule) -> Set<UUID> {
        Set(overlaps(in: schedule).flatMap { [$0.0.id, $0.1.id] })
    }

    static func invalidBlocks(in schedule: Schedule) -> [Block] {
        schedule.blocks.filter { !$0.isValid }
    }

    /// Weekly hours per category (timed blocks only).
    static func weeklyHours(in schedule: Schedule) -> [(Category, Double)] {
        var totals: [Category: Int] = [:]
        for b in schedule.blocks where !b.isAllDay && b.isValid { totals[b.category, default: 0] += b.duration }
        return Category.allCases.compactMap { c in totals[c].map { (c, Double($0) / 60) } }
            .sorted { $0.1 > $1.1 }
    }

    /// Simple lane layout for overlapping blocks within a day column.
    static func lanes(for blocks: [Block]) -> [UUID: (lane: Int, count: Int)] {
        let sorted = blocks.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        var result: [UUID: (Int, Int)] = [:]
        var cluster: [(Block, Int)] = []
        var clusterEnd = -1
        func flush() {
            let count = (cluster.map(\.1).max() ?? 0) + 1
            for (b, lane) in cluster { result[b.id] = (lane, count) }
            cluster.removeAll()
        }
        for b in sorted {
            if b.start >= clusterEnd { flush(); clusterEnd = -1 }
            var laneEnds: [Int: Int] = [:]
            for (cb, l) in cluster { laneEnds[l] = max(laneEnds[l] ?? 0, cb.end) }
            var lane = 0
            while let e = laneEnds[lane], e > b.start { lane += 1 }
            cluster.append((b, lane))
            clusterEnd = max(clusterEnd, b.end)
        }
        flush()
        return result
    }

    /// Times at which displayed state changes: every block boundary plus every `step` minutes, until `until`.
    static func timelineDates(schedule: Schedule, from: Date, until: Date, stepMinutes: Int = 5, calendar: Calendar = calendar) -> [Date] {
        var dates: Set<Date> = [from]
        let occ = occurrences(from: calendar.startOfDay(for: from), to: until, in: schedule, calendar: calendar)
        for o in occ {
            if o.start > from && o.start < until { dates.insert(o.start) }
            if o.end > from && o.end < until { dates.insert(o.end) }
        }
        let step = TimeInterval(stepMinutes * 60)
        var t = (from.timeIntervalSince1970 / step).rounded(.down) * step + step
        while t < until.timeIntervalSince1970 {
            dates.insert(Date(timeIntervalSince1970: t))
            t += step
        }
        return dates.sorted()
    }
}

/// A notification to schedule.
struct PlannedAlert: Hashable, Sendable {
    let identifier: String
    let fireDate: Date
    let occurrence: Occurrence
}

enum NotificationPlanner {
    static let maxPending = 64

    /// Alerts in a rolling window (default 48h), capped below macOS's 64 pending-request limit.
    static func plan(schedule: Schedule, now: Date, windowHours: Int = 48, limit: Int = maxPending - 4,
                     calendar: Calendar = TimeZoneConfig.calendar) -> [PlannedAlert] {
        let end = now.addingTimeInterval(TimeInterval(windowHours * 3600))
        // Include blocks starting slightly after the window whose alert fires inside it.
        let occ = ScheduleEngine.occurrences(from: now, to: end.addingTimeInterval(24 * 3600), in: schedule, calendar: calendar)
        return occ.compactMap { o -> PlannedAlert? in
            guard let lead = o.block.alertMinutesBefore, lead >= 0 else { return nil }
            let fire = o.start.addingTimeInterval(TimeInterval(-lead * 60))
            guard fire > now, fire <= end else { return nil }
            return PlannedAlert(identifier: "block-\(o.id)", fireDate: fire, occurrence: o)
        }
        .sorted { $0.fireDate < $1.fireDate }
        .prefix(limit)
        .map { $0 }
    }
}
