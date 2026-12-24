import Foundation

/// Plain commands the app understands by itself, so the small local model is only asked about the fuzzy ones.
/// Returns nil when the message isn't clearly one of these; the model then decides as before.
enum QuickCommand {
    static func match(_ message: String) -> [AssistantAction]? {
        if let mac = macControl(message) { return mac }
        var t = message.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = t.last, ".!".contains(last) { t.removeLast() }
        for prefix in ["please ", "pls ", "can you ", "could you ", "hey buddy ", "buddy "] where t.lowercased().hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count))
        }
        t = t.trimmingCharacters(in: .whitespaces)
        let lower = t.lowercased()
        // Questions and multi-part requests stay with the model.
        if t.hasSuffix("?") || lower.contains(" and then ") { return nil }

        // Reminders: "remind me to X at 5pm", "remind me tomorrow at 7 to X", "set a reminder for 6pm to X".
        if let r = lower.range(of: #"^(remind me|set a reminder|reminder)\b"#, options: .regularExpression) {
            var rest = String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            rest = rest.replacingOccurrences(of: #"^(for|about)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
            let what: String
            if let to = rest.range(of: #"\b(to|that|about)\s+"#, options: [.regularExpression, .caseInsensitive]) {
                what = stripTime(String(rest[to.upperBound...]))
            } else {
                what = stripTime(rest)
            }
            guard !what.isEmpty, ReminderTime.parse(lower, now: Date()) != nil else { return nil }
            return [.remind(when: t, what: capitalizedFirst(what))]
        }

        // Focus: "focus 25", "focus for 1 hour on physics", "start a 45 minute focus session".
        if lower == "stop focus" || lower == "stop focusing" || lower == "end focus" || lower == "stop the timer" { return [.stopFocus] }
        if let m = lower.range(of: #"^(start (a |an )?)?(focus|pomodoro)\b"#, options: .regularExpression)
            ?? lower.range(of: #"^start (a |an )?\d+\s*(m|min|mins|minute|minutes|h|hr|hour|hours)\b"#, options: .regularExpression) {
            let rest = String(lower[m.lowerBound...])
            var mins = 25
            if let n = rest.range(of: #"\d+"#, options: .regularExpression), let v = Int(rest[n]) {
                mins = rest.range(of: #"\d+\s*(h|hr|hrs|hour|hours)\b"#, options: .regularExpression) != nil ? v * 60 : v
            }
            var title = "Focus"
            if let on = t.range(of: #"\b(on|for)\s+(?!\d)"#, options: [.regularExpression, .caseInsensitive]) {
                let s = t[on.upperBound...].trimmingCharacters(in: .whitespaces)
                if !s.isEmpty { title = capitalizedFirst(s) }
            }
            return [.focus(minutes: max(1, min(mins, 240)), title: title)]
        }

        // Adding: "add gym tomorrow", "add physics revision on friday", "add 2026-11-05 dentist".
        if lower.hasPrefix("add ") {
            var rest = String(t.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            // Repeats ("every monday", "daily", "weekdays") need the model's repeat command.
            if lower.range(of: #"\b(every|each|daily|weekdays|weekends|until)\b"#, options: .regularExpression) != nil { return nil }
            guard let (day, range) = dayWord(in: rest) else { return nil }
            rest.removeSubrange(range)
            rest = rest.replacingOccurrences(of: #"\s+(on|for|to)\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: #"\s+(on|for)\s+(my )?(planner|list|schedule)\b"#, with: "", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            guard !rest.isEmpty, !rest.lowercased().hasPrefix("every") else { return nil }
            return [.add(day: day, title: capitalizedFirst(rest))]
        }

        // Done: "mark gym as done", "done with physics", "i finished the chemistry homework".
        for pattern in [#"^mark (.+?) (as )?(done|complete|completed|finished)$"#, #"^(done with|finished|i finished|i did|completed) (.+)$"#] {
            if let m = lower.range(of: pattern, options: .regularExpression), m.lowerBound == lower.startIndex {
                var title = lower.hasPrefix("mark ") ? String(t.dropFirst(5)) : String(t.drop(while: { $0 != " " }).dropFirst())
                title = title.replacingOccurrences(of: #"^(with|finished|did)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
                    .replacingOccurrences(of: #"\s+(as )?(done|complete|completed|finished)$"#, with: "", options: [.regularExpression, .caseInsensitive])
                    .replacingOccurrences(of: #"^(the|my)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
                if !title.isEmpty { return [.done(title: title)] }
            }
        }

        // Web: "search for X", "google X", "look up X".
        if let m = lower.range(of: #"^(search( the web)?( for)?|google|look up)\s+"#, options: .regularExpression) {
            let q = String(t[m.upperBound...])
            if !q.isEmpty, !AssistantAction.isAboutOwnPlanner(q) { return [.search(q)] }
        }

        // Apps and sites: "open spotify", "launch safari". Files go to the model ("open my physics notes").
        // Not "start": "start revising physics" is a plan, not an app.
        if let m = lower.range(of: #"^(open|launch)\s+"#, options: .regularExpression) {
            let what = String(t[m.upperBound...])
            if !what.isEmpty, what.split(separator: " ").count <= 3, !what.lowercased().hasPrefix("my "),
               !what.lowercased().contains("file") { return [.open(what)] }
        }
        return nil
    }

    /// Finds "tomorrow", "today", "tonight", "(on|next) friday", "yyyy-MM-dd" and returns the planner day word plus where it was.
    private static func dayWord(in s: String) -> (String, Range<String.Index>)? {
        let pattern = #"\b((on|this|next)\s+)?(today|tonight|tomorrow|\d{4}-\d{2}-\d{2}|sunday|monday|tuesday|wednesday|thursday|friday|saturday|sun|mon|tue|tues|wed|thu|thur|thurs|fri|sat)\b"#
        guard let r = s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        var word = s[r].lowercased().replacingOccurrences(of: #"^(on|this)\s+"#, with: "", options: .regularExpression)
        if word == "tonight" { word = "today" }
        let short = ["sun": "sunday", "mon": "monday", "tue": "tuesday", "tues": "tuesday", "wed": "wednesday",
                     "thu": "thursday", "thur": "thursday", "thurs": "thursday", "fri": "friday", "sat": "saturday"]
        let parts = word.split(separator: " ").map(String.init)
        if let last = parts.last, let full = short[last] { word = (parts.count > 1 ? "next " : "") + full }
        return (word, r)
    }

    /// Takes the time words out of a reminder's text: "call methuka tomorrow at 7am" → "call methuka".
    private static func stripTime(_ s: String) -> String {
        let patterns = [
            #"\bin\s+(\d+|an?|half an)\s*(min|mins|minute|minutes|hr|hrs|hour|hours)\b"#,
            #"\b(at|by|around)\s+\d{1,2}([:.]\d{2})?\s*(am|pm|a\.m\.|p\.m\.)?"#,
            #"\b\d{1,2}([:.]\d{2})\s*(am|pm)?\b"#, #"\b\d{1,2}\s*(am|pm)\b"#,
            #"\b((on|this|next)\s+)?(today|tonight|tomorrow|sunday|monday|tuesday|wednesday|thursday|friday|saturday)\b"#,
            #"\b(this\s+|in the\s+)?(morning|afternoon|evening|noon|midday)\b"#, #"\b(on\s+)?\d{4}-\d{2}-\d{2}\b"#,
        ]
        var out = s
        for p in patterns { out = out.replacingOccurrences(of: p, with: " ", options: [.regularExpression, .caseInsensitive]) }
        out = out.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        out = out.replacingOccurrences(of: #"^(to|that|about)\s+|\s+(on|at|by|for|to)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static func capitalizedFirst(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    /// Volume, music and Shortcuts: plain phrases only, so "play football tomorrow" stays a planner task.
    static func macControl(_ message: String) -> [AssistantAction]? {
        let lower = message.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if let r = lower.range(of: #"^(?:run|start)\s+(?:my\s+|the\s+)?(.+?)\s+shortcut$"#, options: .regularExpression) {
            let name = lower[r].replacingOccurrences(of: #"^(?:run|start)\s+(?:my\s+|the\s+)?"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s+shortcut$"#, with: "", options: .regularExpression)
            return [.shortcut(name)]
        }
        if lower.range(of: #"^(?:set\s+)?(?:the\s+)?volume\b|^(?:mute|unmute|louder|quieter)$|^turn (?:it|the volume) (?:up|down)$"#, options: .regularExpression) != nil {
            return [.volume(lower)]
        }
        if lower.range(of: #"^(?:pause|resume|play|stop|skip)(?: the)? (?:music|song|track)$|^(?:next|previous|last) (?:song|track)$|^(?:pause|resume)$"#, options: .regularExpression) != nil {
            return [.media(lower)]
        }
        return nil
    }
}
