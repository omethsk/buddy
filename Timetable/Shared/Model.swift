import Foundation
import SwiftUI

enum Category: String, Codable, CaseIterable, Identifiable, Sendable {
    case school, classes, study, gym, exercise, rest, meals, sleep, projects, client

    var id: String { rawValue }

    var defaultName: String { rawValue.capitalized }
    var displayName: String { Theme.current.name(for: self) }
    var color: Color { Theme.current.color(for: self) }
    var symbol: String { Theme.current.symbol(for: self) }

    var defaultColor: Color {
        // Rich but not neon: clear on big timetable blocks, calm as small dots.
        switch self {
        case .school:   return Color(hex: "#4F6D8F")
        case .classes:  return Color(hex: "#6B6596")
        case .study:    return Color(hex: "#B08A4E")
        case .gym:      return Color(hex: "#A65A55")
        case .exercise: return Color(hex: "#9C6B7E")
        case .rest:     return Color(hex: "#4E8C82")
        case .meals:    return Color(hex: "#6E8B5A")
        case .sleep:    return Color(hex: "#5A6178")
        case .projects: return Color(hex: "#3F7F9A")
        case .client:   return Color(hex: "#8A7558")
        }
    }

    var defaultSymbol: String {
        switch self {
        case .school: return "building.columns"
        case .classes: return "person.3"
        case .study: return "book"
        case .gym: return "dumbbell"
        case .exercise: return "figure.run"
        case .rest: return "cup.and.saucer"
        case .meals: return "fork.knife"
        case .sleep: return "moon.zzz"
        case .projects: return "hammer"
        case .client: return "briefcase"
        }
    }
}

struct Block: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    /// Calendar weekday, 1 = Sunday … 7 = Saturday.
    var weekday: Int
    /// Minutes from midnight.
    var start: Int
    var end: Int
    var title: String
    var category: Category
    var alertMinutesBefore: Int? = 5
    var activeFrom: Date? = nil
    var activeUntil: Date? = nil
    /// An all-day marker (e.g. "time TBC"); not part of now/next or notifications.
    var isAllDay: Bool = false

    var duration: Int { end - start }

    var isValid: Bool { (1...7).contains(weekday) && start >= 0 && end <= 24 * 60 && end > start }

    func overlaps(_ other: Block) -> Bool {
        weekday == other.weekday && id != other.id && !isAllDay && !other.isAllDay
            && start < other.end && other.start < end
    }

    // Decode tolerantly so older files without newer keys still load.
    enum CodingKeys: String, CodingKey { case id, weekday, start, end, title, category, alertMinutesBefore, activeFrom, activeUntil, isAllDay }

    init(id: UUID = UUID(), weekday: Int, start: Int, end: Int, title: String, category: Category,
         alertMinutesBefore: Int? = 5, activeFrom: Date? = nil, activeUntil: Date? = nil, isAllDay: Bool = false) {
        self.id = id; self.weekday = weekday; self.start = start; self.end = end; self.title = title
        self.category = category; self.alertMinutesBefore = alertMinutesBefore
        self.activeFrom = activeFrom; self.activeUntil = activeUntil; self.isAllDay = isAllDay
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        weekday = try c.decode(Int.self, forKey: .weekday)
        start = try c.decode(Int.self, forKey: .start)
        end = try c.decode(Int.self, forKey: .end)
        title = try c.decode(String.self, forKey: .title)
        category = try c.decode(Category.self, forKey: .category)
        alertMinutesBefore = try c.decodeIfPresent(Int.self, forKey: .alertMinutesBefore)
        activeFrom = try c.decodeIfPresent(Date.self, forKey: .activeFrom)
        activeUntil = try c.decodeIfPresent(Date.self, forKey: .activeUntil)
        isAllDay = try c.decodeIfPresent(Bool.self, forKey: .isAllDay) ?? false
    }
}

struct Schedule: Codable, Equatable, Sendable {
    var version: Int = 1
    var blocks: [Block]
    var birthdays: [Birthday] = []
    var tasks: [PlannerTask] = []
    var taskTemplate: [TemplateTask] = []
    var plannedWeeks: [String] = []

    init(version: Int = 1, blocks: [Block], birthdays: [Birthday] = [], tasks: [PlannerTask] = [],
         taskTemplate: [TemplateTask] = [], plannedWeeks: [String] = []) {
        self.version = version; self.blocks = blocks; self.birthdays = birthdays
        self.tasks = tasks; self.taskTemplate = taskTemplate; self.plannedWeeks = plannedWeeks
    }

    enum CodingKeys: String, CodingKey { case version, blocks, birthdays, tasks, taskTemplate, plannedWeeks }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        blocks = try c.decode([Block].self, forKey: .blocks)
        birthdays = try c.decodeIfPresent([Birthday].self, forKey: .birthdays) ?? []
        tasks = try c.decodeIfPresent([PlannerTask].self, forKey: .tasks) ?? []
        taskTemplate = try c.decodeIfPresent([TemplateTask].self, forKey: .taskTemplate) ?? []
        plannedWeeks = try c.decodeIfPresent([String].self, forKey: .plannedWeeks) ?? []
    }
}

enum TimeZoneConfig {
    static let timeZone = TimeZone.current

    static var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        cal.locale = Locale(identifier: "en_US_POSIX")
        return cal
    }
}

enum Weekday {
    /// Display order, Monday first.
    static let displayOrder = [2, 3, 4, 5, 6, 7, 1]
    static func shortName(_ weekday: Int) -> String {
        ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][(weekday - 1) % 7]
    }
    static func name(_ weekday: Int) -> String {
        ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"][(weekday - 1) % 7]
    }
}

enum TimeFormat {
    static func clock(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    static func remaining(_ seconds: TimeInterval) -> String {
        let total = max(0, Int((seconds / 60).rounded(.up)))
        if total < 60 { return "\(total)m" }
        let h = total / 60, m = total % 60
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }
}
