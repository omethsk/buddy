import Foundation

/// Reads when a reminder should go off: "in 20 minutes", "5pm", "tomorrow 7:30am", "friday at 6", "tonight",
/// "2026-11-05 14:00". A time with no day means today, or tomorrow if that time has already passed.
/// A day with no time means 9:00.
enum ReminderTime {
    static func parse(_ text: String, now: Date) -> Date? {
        let cal = TimeZoneConfig.calendar
        var t = " " + text.lowercased().replacingOccurrences(of: ",", with: " ") + " "

        // Relative: "in 20 minutes", "in 2 hours", "in an hour", "in half an hour".
        if let m = t.range(of: #"\bin\s+(\d+|an?|half an)\s*(min|mins|minute|minutes|hr|hrs|hour|hours)\b"#, options: .regularExpression) {
            let s = String(t[m])
            let n: Double = s.contains("half") ? 0.5 : (s.range(of: #"\d+"#, options: .regularExpression).map { Double(s[$0]) ?? 1 } ?? 1)
            let minutes = s.contains("h") && !s.contains("min") ? n * 60 : (s.contains("half") ? 30 : n)
            return now.addingTimeInterval(minutes * 60)
        }

        // Time of day.
        var minute: Int?
        if let m = t.range(of: #"\b(\d{1,2})(?::|\.)(\d{2})\s*(am|pm|a\.m\.|p\.m\.)?"#, options: .regularExpression) {
            minute = clock(String(t[m]))
            t.removeSubrange(m)
        } else if let m = t.range(of: #"\b(\d{1,2})\s*(am|pm|a\.m\.|p\.m\.)"#, options: .regularExpression) {
            minute = clock(String(t[m]))
            t.removeSubrange(m)
        } else if let m = t.range(of: #"\bat\s+(\d{1,2})\b"#, options: .regularExpression) {
            // "at 6": school-day sense — 1–6 means pm, 7–11 am, 12+ as is.
            let h = Int(t[m].filter(\.isNumber)) ?? 9
            minute = (h >= 1 && h <= 6 ? h + 12 : h) * 60
            t.removeSubrange(m)
        }
        let parts: [(String, Int)] = [("tonight", 20 * 60), ("this evening", 18 * 60), ("evening", 18 * 60), ("this afternoon", 15 * 60),
                                      ("afternoon", 15 * 60), ("this morning", 8 * 60), ("morning", 8 * 60), ("noon", 12 * 60), ("midday", 12 * 60)]
        if minute == nil, let p = parts.first(where: { t.contains($0.0) }) { minute = p.1 }

        // Day.
        var day: Date?
        let today = cal.startOfDay(for: now)
        if let m = t.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression) { day = PlannerDay.date(String(t[m])) }
        else if t.contains("tomorrow") { day = cal.date(byAdding: .day, value: 1, to: today) }
        else if t.contains("today") || t.contains("tonight") { day = today }
        else {
            let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
            if let i = names.firstIndex(where: { t.contains($0) || t.contains(" " + $0.prefix(3) + " ") }) {
                var diff = (i + 1 - cal.component(.weekday, from: today) + 7) % 7
                if diff == 0, t.contains("next") { diff = 7 }
                day = cal.date(byAdding: .day, value: diff, to: today)
            }
        }

        guard minute != nil || day != nil else { return nil }
        let d = day ?? today
        guard var result = cal.date(byAdding: .minute, value: minute ?? 9 * 60, to: d) else { return nil }
        // A bare time that has already passed today means tomorrow.
        if day == nil, result <= now { result = cal.date(byAdding: .day, value: 1, to: result)! }
        return result
    }

    /// "5pm" → 1020, "7:30 am" → 450, "17:45" → 1065.
    private static func clock(_ s: String) -> Int? {
        let nums = s.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard var h = nums.first, h <= 23 else { return nil }
        let m = nums.count > 1 ? nums[1] : 0
        let pm = s.contains("p"), am = s.contains("a")
        if pm && h < 12 { h += 12 }
        if am && h == 12 { h = 0 }
        return h * 60 + min(m, 59)
    }
}
