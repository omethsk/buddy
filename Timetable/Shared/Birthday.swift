import Foundation

struct Birthday: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String
    /// The name without a trailing "'s birthday", so "It's \(person)'s birthday" never doubles up.
    var person: String {
        for suffix in ["'s birthday", "’s birthday", " birthday"] where name.lowercased().hasSuffix(suffix) {
            let trimmed = String(name.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { return trimmed }
        }
        return name
    }
    var month: Int
    var day: Int
    /// Birth year, if known (used to show the age they're turning).
    var year: Int?
    /// Extra reminder this many days before (nil = only on the day).
    var remindDaysBefore: Int? = 1
    var note: String = ""

    var isValid: Bool {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, (1...12).contains(month) else { return false }
        // Validate against a leap year so 29 Feb is allowed.
        let cal = TimeZoneConfig.calendar
        guard let d = cal.date(from: DateComponents(year: 2024, month: month, day: day)) else { return false }
        return cal.component(.day, from: d) == day
    }

    enum CodingKeys: String, CodingKey { case id, name, month, day, year, remindDaysBefore, note }

    init(id: UUID = UUID(), name: String, month: Int, day: Int, year: Int? = nil, remindDaysBefore: Int? = 1, note: String = "") {
        self.id = id; self.name = name; self.month = month; self.day = day
        self.year = year; self.remindDaysBefore = remindDaysBefore; self.note = note
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        month = try c.decode(Int.self, forKey: .month)
        day = try c.decode(Int.self, forKey: .day)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        remindDaysBefore = try c.decodeIfPresent(Int.self, forKey: .remindDaysBefore)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

struct BirthdayOccurrence: Hashable, Identifiable, Sendable {
    let birthday: Birthday
    /// Start of the day it's celebrated (local time).
    let date: Date
    /// Age they turn, if the birth year is known.
    let turning: Int?
    /// Whole days from today (0 = today).
    let daysAway: Int
    var id: String { "\(birthday.id.uuidString)-\(Int(date.timeIntervalSince1970))" }

    var label: String {
        switch daysAway {
        case 0: return "Today"
        case 1: return "Tomorrow"
        default: return "in \(daysAway) days"
        }
    }
}

enum BirthdayEngine {
    /// The date the birthday falls on in `year`. 29 Feb moves to 28 Feb in non-leap years.
    static func celebration(of b: Birthday, in year: Int, calendar: Calendar = TimeZoneConfig.calendar) -> Date? {
        var day = b.day
        if b.month == 2 && b.day == 29 {
            let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
            if !leap { day = 28 }
        }
        return calendar.date(from: DateComponents(year: year, month: b.month, day: day))
    }

    /// The next celebration on or after the day containing `date`.
    static func next(_ b: Birthday, from date: Date, calendar: Calendar = TimeZoneConfig.calendar) -> BirthdayOccurrence? {
        guard b.isValid else { return nil }
        let today = calendar.startOfDay(for: date)
        let year = calendar.component(.year, from: today)
        for y in [year, year + 1] {
            if let d = celebration(of: b, in: y, calendar: calendar), d >= today {
                let days = calendar.dateComponents([.day], from: today, to: d).day ?? 0
                return BirthdayOccurrence(birthday: b, date: d, turning: b.year.map { y - $0 }, daysAway: days)
            }
        }
        return nil
    }

    /// Upcoming birthdays within `withinDays` (inclusive), soonest first.
    static func upcoming(_ birthdays: [Birthday], from date: Date, withinDays: Int = 366,
                         calendar: Calendar = TimeZoneConfig.calendar) -> [BirthdayOccurrence] {
        birthdays.compactMap { next($0, from: date, calendar: calendar) }
            .filter { $0.daysAway <= withinDays }
            .sorted { ($0.daysAway, $0.birthday.name) < ($1.daysAway, $1.birthday.name) }
    }

    static func today(_ birthdays: [Birthday], date: Date, calendar: Calendar = TimeZoneConfig.calendar) -> [BirthdayOccurrence] {
        upcoming(birthdays, from: date, withinDays: 0, calendar: calendar)
    }

    /// Reminder fire times: 09:00 on the day, plus 09:00 `remindDaysBefore` days earlier.
    static let reminderMinute = 9 * 60

    static func reminders(_ birthdays: [Birthday], now: Date, windowHours: Int,
                          calendar: Calendar = TimeZoneConfig.calendar) -> [(id: String, fire: Date, occurrence: BirthdayOccurrence, daysBefore: Int)] {
        let end = now.addingTimeInterval(TimeInterval(windowHours * 3600))
        var out: [(String, Date, BirthdayOccurrence, Int)] = []
        // Look at the birthday occurring up to a year out, but only keep reminders inside the window.
        for o in upcoming(birthdays, from: now, calendar: calendar) {
            var offsets = [0]
            if let d = o.birthday.remindDaysBefore, d > 0 { offsets.append(d) }
            for off in offsets {
                guard let day = calendar.date(byAdding: .day, value: -off, to: o.date) else { continue }
                let fire = day.addingTimeInterval(TimeInterval(reminderMinute * 60))
                if fire > now && fire <= end { out.append(("birthday-\(o.id)-\(off)", fire, o, off)) }
            }
        }
        return out.sorted { $0.1 < $1.1 }.map { (id: $0.0, fire: $0.1, occurrence: $0.2, daysBefore: $0.3) }
    }
}
