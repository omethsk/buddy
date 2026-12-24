import EventKit
import UserNotifications

/// "Remind me…": a real reminder in Apple's Reminders app (alerts on your Mac and iPhone, and Sapphire can
/// mirror it), or, if Reminders access isn't allowed, a Timetable notification at the same time.
@MainActor
enum RemindersBridge {
    private static let store = EKEventStore()

    /// Returns a short description of what was set up.
    static func remind(_ what: String, at date: Date) async -> String {
        let when = date.formatted(Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).weekday(.abbreviated).day().month(.abbreviated).hour().minute())
        if await hasAccess() {
            let r = EKReminder(eventStore: store)
            r.title = what
            r.calendar = store.defaultCalendarForNewReminders()
            var comps = TimeZoneConfig.calendar.dateComponents(in: TimeZoneConfig.timeZone, from: date)
            comps.nanosecond = nil
            r.dueDateComponents = comps
            r.addAlarm(EKAlarm(absoluteDate: date))
            do {
                try store.save(r, commit: true)
                return "Reminder set in Reminders: “\(what)”, \(when)"
            } catch {
                // Fall through to a notification.
            }
        }
        let c = UNMutableNotificationContent()
        c.title = "Reminder"
        c.body = what
        c.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "remind-\(UUID().uuidString)", content: c, trigger: trigger))
        return "I'll notify you: “\(what)”, \(when) (Reminders access is off, so this is a Buddy notification)"
    }

    private static func hasAccess() async -> Bool {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: return true
        case .notDetermined: return (try? await store.requestFullAccessToReminders()) ?? false
        default: return false
        }
    }
}
