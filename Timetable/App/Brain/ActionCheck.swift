import Foundation

/// Checks what the model asked for against the real planner before anything changes.
/// Clear requests go through with exact titles, unclear ones become a question, impossible ones are skipped.
enum ActionCheck {
    struct Planner {
        var now: Date
        /// Unfinished titles, today's first.
        var open: [String]
        var repeating: [String]
        var titlesOn: (Date) -> [String]
    }

    struct Question: Equatable {
        var text: String
        /// Button label → what to do if it's pressed.
        var options: [(label: String, actions: [AssistantAction])]
        static func == (a: Question, b: Question) -> Bool { a.text == b.text && a.options.map(\.label) == b.options.map(\.label) }
    }

    struct Result: Equatable {
        var approved: [AssistantAction] = []
        var skipped: [String] = []
        var question: Question?
    }

    static let cancel = "Never mind"
    /// More copies than this is probably a misread, so it needs a yes first.
    static let manyCopies = 31

    static func check(_ actions: [AssistantAction], planner: Planner) -> Result {
        var r = Result()
        for a in actions {
            switch a {
            case .add(let day, _):
                if AssistantAction.resolveDay(day, now: planner.now) == nil { r.skipped.append("Nothing added: couldn't tell which day “\(day)” is") } else { r.approved.append(a) }
            case .addRepeat(let weekdays, let until, let title):
                let n = copies(weekdays: weekdays, until: until, now: planner.now)
                if n == 0 { r.skipped.append("Nothing added: no matching days for “\(title)”") }
                else if n > manyCopies { ask(&r, "Add “\(title)” to \(n) days?", [("Add \(n) days", [a])]) }
                else { r.approved.append(a) }
            case .remove(let day, let title):
                guard let d = AssistantAction.resolveDay(day, now: planner.now) else {
                    r.skipped.append("Nothing removed: couldn't tell which day “\(day)” is"); continue
                }
                resolve(title, among: planner.titlesOn(d), verb: "remove", missing: "Nothing removed: no “\(title)” on that day", &r) { .remove(day: day, title: $0) }
            case .done(let title):
                resolve(title, among: planner.open, verb: "tick", missing: "Nothing ticked: no open task called “\(title)”", &r) { .done(title: $0) }
            case .removeEvery(let title):
                // Wipes every upcoming copy, so even a clear match gets a yes first.
                let found = matches(title, in: planner.repeating)
                if found.isEmpty { r.skipped.append("Nothing changed: “\(title)” isn't repeating") }
                else if found.count == 1 { ask(&r, "Stop “\(found[0])” repeating and remove its upcoming copies?", [("Stop repeating", [.removeEvery(title: found[0])])]) }
                else { ask(&r, "Which one should stop repeating?", found.prefix(4).map { ($0, [.removeEvery(title: $0)]) }) }
            default:
                r.approved.append(a)
            }
        }
        return r
    }

    /// Exact titles first, then whole words: "maths" finds "Combined maths revision" but "art" doesn't find "Start project".
    static func matches(_ query: String, in titles: [String]) -> [String] {
        var seen = Set<String>()
        let unique = titles.filter { seen.insert($0.lowercased()).inserted }
        if let exact = unique.first(where: { $0.caseInsensitiveCompare(query) == .orderedSame }) { return [exact] }
        let wanted = words(query)
        guard !wanted.isEmpty else { return [] }
        return unique.filter { wanted.isSubset(of: words($0)) }
    }

    private static func words(_ s: String) -> Set<String> {
        Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)).subtracting(["the", "a", "an", "my"])
    }

    private static func resolve(_ title: String, among titles: [String], verb: String, missing: String, _ r: inout Result, make: (String) -> AssistantAction) {
        let found = matches(title, in: titles)
        switch found.count {
        case 0: r.skipped.append(missing)
        case 1: r.approved.append(make(found[0]))
        default: ask(&r, "Which one should I \(verb)?", found.prefix(4).map { ($0, [make($0)]) })
        }
    }

    /// One question at a time; anything else unclear is reported rather than guessed.
    private static func ask(_ r: inout Result, _ text: String, _ options: [(String, [AssistantAction])]) {
        guard r.question == nil else { r.skipped.append("Left for later: \(text)"); return }
        r.question = Question(text: text, options: options.map { (label: $0.0, actions: $0.1) })
    }

    private static func copies(weekdays: Set<Int>?, until: Date, now: Date) -> Int {
        let cal = TimeZoneConfig.calendar
        var d = cal.startOfDay(for: now), n = 0
        while d <= until, n <= 3660 {
            if weekdays?.contains(cal.component(.weekday, from: d)) ?? true { n += 1 }
            d = cal.date(byAdding: .day, value: 1, to: d)!
        }
        return n
    }
}
