import EventKit

/// Your Calendar events (exams, appointments, outings) for Buddy's picture of the week. Read-only.
@MainActor
enum CalendarBridge {
    private static let store = EKEventStore()
    /// Events per planner day key, refreshed before each answer.
    private(set) static var byDay: [String: [String]] = [:]

    static func refresh(from now: Date, days: Int = 7) async {
        guard await hasAccess() else { byDay = [:]; return }
        let cal = TimeZoneConfig.calendar
        let start = cal.startOfDay(for: now)
        guard let end = cal.date(byAdding: .day, value: days, to: start) else { return }
        let fmt = Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .filter { !$0.calendar.title.lowercased().contains("birthday") }
            .sorted { $0.startDate < $1.startDate }
        var out: [String: [String]] = [:]
        for e in events {
            let title = e.title ?? "Event"
            let line = e.isAllDay ? "- \(title) (calendar, all day)" : "- \(e.startDate.formatted(fmt))–\(e.endDate.formatted(fmt)) \(title) (calendar)"
            out[PlannerDay.key(e.startDate), default: []].append(line)
        }
        byDay = out
    }

    private static func hasAccess() async -> Bool {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return true
        case .notDetermined: return (try? await store.requestFullAccessToEvents()) ?? false
        default: return false
        }
    }
}
