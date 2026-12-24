import Foundation

/// Exports the schedule as weekly recurring events.
enum ICSExporter {
    static func export(_ schedule: Schedule, now: Date = Date(), calendar: Calendar = TimeZoneConfig.calendar) -> String {
        let tz = calendar.timeZone.identifier
        let local = DateFormatter()
        local.calendar = calendar; local.timeZone = calendar.timeZone
        local.locale = Locale(identifier: "en_US_POSIX")
        local.dateFormat = "yyyyMMdd'T'HHmmss"
        let dateOnly = DateFormatter()
        dateOnly.calendar = calendar; dateOnly.timeZone = calendar.timeZone
        dateOnly.locale = Locale(identifier: "en_US_POSIX")
        dateOnly.dateFormat = "yyyyMMdd"
        let utc = DateFormatter()
        utc.locale = Locale(identifier: "en_US_POSIX"); utc.timeZone = TimeZone(identifier: "UTC")
        utc.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let byDay = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]

        var lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//osk//Timetable//EN", "CALSCALE:GREGORIAN"]
        let today = calendar.startOfDay(for: now)
        for b in schedule.blocks where b.isValid {
            let anchor = max(today, b.activeFrom.map { calendar.startOfDay(for: $0) } ?? today)
            // First date on/after anchor with the block's weekday.
            var first = anchor
            while calendar.component(.weekday, from: first) != b.weekday {
                first = calendar.date(byAdding: .day, value: 1, to: first)!
            }
            lines.append("BEGIN:VEVENT")
            lines.append("UID:\(b.id.uuidString)@timetable.osk")
            lines.append("DTSTAMP:\(utc.string(from: now))")
            lines.append("SUMMARY:\(escape(b.title))")
            lines.append("CATEGORIES:\(b.category.displayName)")
            if b.isAllDay {
                lines.append("DTSTART;VALUE=DATE:\(dateOnly.string(from: first))")
                lines.append("DTEND;VALUE=DATE:\(dateOnly.string(from: calendar.date(byAdding: .day, value: 1, to: first)!))")
            } else {
                let s = first.addingTimeInterval(TimeInterval(b.start * 60))
                let e = first.addingTimeInterval(TimeInterval(b.end * 60))
                lines.append("DTSTART;TZID=\(tz):\(local.string(from: s))")
                lines.append("DTEND;TZID=\(tz):\(local.string(from: e))")
            }
            var rrule = "RRULE:FREQ=WEEKLY;BYDAY=\(byDay[b.weekday - 1])"
            if let until = b.activeUntil {
                let endOfDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: until))!
                rrule += ";UNTIL=\(utc.string(from: endOfDay))"
            }
            lines.append(rrule)
            if let lead = b.alertMinutesBefore, !b.isAllDay {
                lines += ["BEGIN:VALARM", "ACTION:DISPLAY", "DESCRIPTION:\(escape(b.title))",
                          "TRIGGER:-PT\(lead)M", "END:VALARM"]
            }
            lines.append("END:VEVENT")
        }
        lines.append("END:VCALENDAR")
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}
