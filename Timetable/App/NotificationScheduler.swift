import Foundation
import UserNotifications

/// Keeps a rolling ~48h window of block alerts pending.
final class NotificationScheduler: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let center = UNUserNotificationCenter.current()
    private static let prefix = "block-"

    static let taskCategory = "PLANNER_TASK"
    static let markDone = "MARK_DONE"
    static let snooze = "SNOOZE_10"

    /// Called when "Mark Done" is pressed on a task notification.
    var onMarkDone: (@MainActor (UUID) -> Void)?

    override init() {
        super.init()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.taskCategory, actions: [
                UNNotificationAction(identifier: Self.markDone, title: "Mark Done", options: []),
                UNNotificationAction(identifier: Self.snooze, title: "Snooze 10 min", options: []),
            ], intentIdentifiers: [])
        ])
    }

    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func reschedule(schedule: Schedule, now: Date = Date()) async {
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(Self.prefix) })

        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }

        for alert in NotificationPlanner.plan(schedule: schedule, now: now) {
            let content = UNMutableNotificationContent()
            let b = alert.occurrence.block
            content.title = b.title
            let lead = b.alertMinutesBefore ?? 0
            content.body = lead == 0
                ? "Starting now · \(TimeFormat.clock(b.start))–\(TimeFormat.clock(b.end))"
                : "Starts in \(lead) min · \(TimeFormat.clock(b.start))–\(TimeFormat.clock(b.end))"
            content.sound = .default
            content.threadIdentifier = b.category.rawValue
            let comps = TimeZoneConfig.calendar.dateComponents(in: TimeZoneConfig.timeZone, from: alert.fireDate)
            let trigger = UNCalendarNotificationTrigger(
                dateMatching: DateComponents(timeZone: TimeZoneConfig.timeZone, year: comps.year, month: comps.month,
                                             day: comps.day, hour: comps.hour, minute: comps.minute, second: comps.second),
                repeats: false)
            try? await center.add(UNNotificationRequest(identifier: alert.identifier, content: content, trigger: trigger))
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .sound] }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        guard let raw = content.userInfo["taskID"] as? String, let id = UUID(uuidString: raw) else { return }
        switch response.actionIdentifier {
        case Self.markDone:
            await onMarkDone?(id)
        case Self.snooze:
            let again = content.mutableCopy() as! UNMutableNotificationContent
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 600, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: "task-snooze-\(raw)", content: again, trigger: trigger))
        default: break
        }
    }
}
