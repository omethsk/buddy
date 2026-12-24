import Foundation

/// Turns one line of text into blocks or a birthday.
///
///   "Gym mon wed fri 5pm-7pm"         → three Gym blocks
///   "Piano weekends 9:30-10:30 #classes"
///   "Read daily 21-21:30 !10"         → alert 10 min before
///   "bday Amma oct 28 1980"           → birthday
enum QuickEntry: Equatable {
    case blocks([Block])
    case birthday(Birthday)
}

enum QuickEntryParser {
    struct Failure: Error, Equatable { let message: String }

    private static let dayWords: [String: [Int]] = [
        "sun": [1], "sunday": [1], "mon": [2], "monday": [2], "tue": [3], "tues": [3], "tuesday": [3],
        "wed": [4], "wednesday": [4], "thu": [5], "thur": [5], "thurs": [5], "thursday": [5],
        "fri": [6], "friday": [6], "sat": [7], "saturday": [7],
        "weekdays": [2, 3, 4, 5, 6], "weekday": [2, 3, 4, 5, 6], "weekends": [7, 1], "weekend": [7, 1],
        "daily": [1, 2, 3, 4, 5, 6, 7], "everyday": [1, 2, 3, 4, 5, 6, 7],
    ]

    private static let monthWords: [String: Int] = {
        var m: [String: Int] = [:]
        let names = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
        for (i, n) in names.enumerated() { m[n] = i + 1; m[String(n.prefix(3))] = i + 1 }
        m["sept"] = 9
        return m
    }()

    /// Words in a title that hint at a category.
    private static let categoryHints: [(Category, [String])] = [
        (.gym, ["gym", "workout", "lift"]),
        (.exercise, ["run", "skipping", "exercise", "walk", "yoga", "swim"]),
        (.meals, ["lunch", "dinner", "breakfast", "meal", "eat"]),
        (.sleep, ["sleep", "bed", "wind"]),
        (.rest, ["rest", "break", "nap", "free", "relax"]),
        (.school, ["school"]),
        (.classes, ["class", "lesson", "tuition", "orchestra", "lecture"]),
        (.study, ["study", "revision", "revise", "homework", "read", "maths", "physics", "chemistry", "paper"]),
        (.projects, ["project", "code", "build"]),
        (.client, ["client", "work", "meeting"]),
    ]

    static func parse(_ text: String, defaultWeekday: Int, defaultAlert: Int? = 5, now: Date = Date()) -> Result<QuickEntry, Failure> {
        let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return .failure(Failure(message: "Type something like “Gym fri 5pm-7pm”")) }
        if ["bday", "birthday", "b-day", "🎂"].contains(tokens[0].lowercased()) {
            return parseBirthday(Array(tokens.dropFirst()), now: now)
        }

        var days: [Int] = []
        var range: (Int, Int)?
        var category: Category?
        var alert: Int?? = .none
        var titleWords: [String] = []

        for t in tokens {
            let lower = t.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ","))
            if let d = dayWords[lower] { days += d; continue }
            if lower.hasPrefix("#"), let c = Category(rawValue: String(lower.dropFirst())) { category = c; continue }
            if lower.hasPrefix("!") {
                let rest = lower.dropFirst()
                if rest == "off" || rest == "none" { alert = .some(nil); continue }
                if let n = Int(rest.replacingOccurrences(of: "m", with: "")) { alert = .some(n); continue }
            }
            if range == nil, let r = parseRange(lower) { range = r; continue }
            titleWords.append(t)
        }

        guard let (start, end) = range else { return .failure(Failure(message: "Add a time, e.g. 17:00-19:00 or 5pm-7pm")) }
        guard end > start else { return .failure(Failure(message: "End time must be after start time")) }
        let title = titleWords.joined(separator: " ")
        guard !title.isEmpty else { return .failure(Failure(message: "Add a title")) }
        if days.isEmpty { days = [defaultWeekday] }
        let cat = category ?? guessCategory(title)
        var seen = Set<Int>()
        let blocks = days.filter { seen.insert($0).inserted }.map {
            Block(weekday: $0, start: start, end: end, title: title, category: cat,
                  alertMinutesBefore: alert ?? defaultAlert)
        }
        return .success(.blocks(blocks))
    }

    /// "Call bank 5pm" → ("Call bank", 17:00). Accepts "@5pm", "at 17:30", "5:30pm", "17:30".
    static func splitTaskTime(_ text: String) -> (title: String, minute: Int?) {
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var minute: Int?
        for i in words.indices.reversed() {
            let w = words[i].lowercased()
            let raw = w.hasPrefix("@") ? String(w.dropFirst()) : w
            let looksLikeTime = w.hasPrefix("@") || raw.hasSuffix("am") || raw.hasSuffix("pm") || raw.contains(":")
            if looksLikeTime, let m = parseTime(raw), m < 24 * 60 {
                minute = m
                words.remove(at: i)
                if i > 0, words[i - 1].lowercased() == "at" { words.remove(at: i - 1) }
                break
            }
        }
        return (words.joined(separator: " "), minute)
    }

    /// Like `guessCategory`, but nil when nothing in the title matches.
    static func guessCategoryIfObvious(_ title: String) -> Category? {
        let words = title.lowercased()
        return categoryHints.first { $0.1.contains(where: { words.contains($0) }) }?.0
    }

    static func guessCategory(_ title: String) -> Category {
        let words = title.lowercased()
        for (c, hints) in categoryHints where hints.contains(where: { words.contains($0) }) { return c }
        return .study
    }

    /// "17:00-19:00", "5pm-7pm", "5-7pm", "17-19", "9.30-10.30"
    static func parseRange(_ s: String) -> (Int, Int)? {
        let parts = s.replacingOccurrences(of: "–", with: "-").split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return nil }
        // "5-7pm": the end's am/pm applies to the start too.
        let endSuffix = parts[1].hasSuffix("pm") ? "pm" : parts[1].hasSuffix("am") ? "am" : ""
        let startText = (parts[0].hasSuffix("am") || parts[0].hasSuffix("pm")) ? parts[0] : parts[0] + endSuffix
        guard var a = parseTime(startText), let b = parseTime(parts[1]) else { return nil }
        // "11-1pm": start would be 23:00 – assume it's the morning instead.
        if endSuffix == "pm", a > b, a >= 12 * 60 { a -= 12 * 60 }
        return (a, b)
    }

    static func parseTime(_ raw: String) -> Int? {
        var s = raw.lowercased()
        var meridiem: String?
        for m in ["am", "pm"] where s.hasSuffix(m) { meridiem = m; s.removeLast(2) }
        let comps = s.split(whereSeparator: { $0 == ":" || $0 == "." }).map(String.init)
        guard (1...2).contains(comps.count), var h = Int(comps[0]) else { return nil }
        let m = comps.count == 2 ? Int(comps[1]) : 0
        guard let m, (0..<60).contains(m) else { return nil }
        if let meridiem {
            guard (1...12).contains(h) else { return nil }
            if meridiem == "pm" && h != 12 { h += 12 }
            if meridiem == "am" && h == 12 { h = 0 }
        }
        guard (0...24).contains(h), h * 60 + m <= 24 * 60 else { return nil }
        return h * 60 + m
    }

    /// "Amma oct 28 1980", "Amma 28 october", "Amma 28/10/1980"
    static func parseBirthday(_ tokens: [String], now: Date) -> Result<QuickEntry, Failure> {
        var month: Int?, day: Int?, year: Int?
        var nameWords: [String] = []
        for t in tokens {
            let lower = t.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ","))
            if let m = monthWords[lower] { month = m; continue }
            let slash = lower.split(separator: "/").compactMap { Int($0) }
            if slash.count >= 2, lower.contains("/") {
                day = slash[0]; month = slash[1]
                if slash.count == 3 { year = slash[2] < 100 ? 2000 + slash[2] : slash[2] }
                continue
            }
            let digits = lower.trimmingCharacters(in: CharacterSet(charactersIn: "stndrh"))
            if let n = Int(digits) {
                if n > 31 { year = n } else if day == nil { day = n }
                continue
            }
            nameWords.append(t)
        }
        let name = nameWords.joined(separator: " ")
        guard !name.isEmpty else { return .failure(Failure(message: "Add a name, e.g. “bday Amma oct 28”")) }
        guard let month, let day else { return .failure(Failure(message: "Add a date, e.g. oct 28 or 28/10")) }
        let b = Birthday(name: name, month: month, day: day, year: year)
        guard b.isValid else { return .failure(Failure(message: "That date doesn't exist")) }
        return .success(.birthday(b))
    }
}
