import Foundation

/// The assistant's long-term memory: an Obsidian-compatible folder of Markdown notes.
///
/// Layout:
///   Home.md                 index linking every topic
///   <Topic>.md              one bullet per fact, e.g. "- Prefers studying 9–11am (2026-10-30)"
///   People/<Name>.md        facts about a person
///   Journal/yyyy-MM-dd.md   daily log written by the app
/// Everything is plain text, so the user can read, edit or delete any of it in Obsidian.
struct BrainVault {
    let root: URL

    static let topics = ["About me", "Preferences", "Goals", "Habits", "Studies", "Health", "Routines"]

    /// One remembered line, used for search.
    struct Memory: Equatable, Hashable {
        let note: String
        let text: String
    }

    private var fm: FileManager { .default }

    func prepare() {
        try? fm.createDirectory(at: root.appendingPathComponent("Journal"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: root.appendingPathComponent("People"), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url(for: "About me").path) {
            write("About me", "# About me\n\nWhat the Timetable assistant has learned about you. Edit or delete anything.\n\n")
        }
        rebuildHome()
    }

    // MARK: Notes

    /// "People/Amaya" → <root>/People/Amaya.md
    func url(for note: String) -> URL { root.appendingPathComponent(note + ".md") }

    func read(_ note: String) -> String? { try? String(contentsOf: url(for: note), encoding: .utf8) }

    func write(_ note: String, _ text: String) {
        let u = url(for: note)
        try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: u, atomically: true, encoding: .utf8)
    }

    /// Every note path relative to the root, without ".md".
    func allNotes() -> [String] {
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        let base = root.standardizedFileURL.path + "/"
        return e.compactMap { $0 as? URL }.filter { $0.pathExtension == "md" }
            .map { String($0.standardizedFileURL.path.dropFirst(base.count).dropLast(3)) }
            .sorted()
    }

    /// Maps a topic the model suggested to a note: known topics, "Person: X" → People/X, else a tidy title.
    static func noteName(forTopic topic: String) -> String {
        let t = topic.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "*#[]")))
        let lower = t.lowercased()
        for prefix in ["person:", "people:", "person -", "people/"] where lower.hasPrefix(prefix) {
            let name = clean(String(t.dropFirst(prefix.count)))
            return name.isEmpty ? "About me" : "People/" + name
        }
        if let known = topics.first(where: { $0.lowercased() == lower || $0.lowercased() == lower + "s" }) { return known }
        let name = clean(t)
        return name.isEmpty || name.lowercased() == "me" || name.lowercased() == "user" ? "About me" : name
    }

    private static func clean(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?*\"<>|#^[]")
        let words = s.components(separatedBy: bad).joined().split(separator: " ").prefix(5)
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// Adds a fact as a bullet unless the note already says much the same thing. Returns true if added.
    @discardableResult
    func remember(_ fact: String, in note: String, on day: String) -> Bool {
        let f = fact.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "-•* ")))
        guard f.count >= 4 else { return false }
        var text = read(note) ?? "# \(note.split(separator: "/").last ?? "")\n\n"
        if Self.facts(in: text).contains(where: { Self.similar($0, f) }) { return false }
        if !text.hasSuffix("\n") { text += "\n" }
        text += "- \(f) (\(day))\n"
        write(note, text)
        if !note.hasPrefix("Journal/") { rebuildHome() }
        return true
    }

    /// Removes every bullet in every note that matches `fact` closely. Returns how many were removed.
    @discardableResult
    func forget(_ fact: String) -> Int {
        var removed = 0
        for n in allNotes() where n != "Home" {
            guard let text = read(n) else { continue }
            let lines = text.components(separatedBy: "\n")
            let kept = lines.filter { line in
                guard line.hasPrefix("- ") else { return true }
                let hit = Self.similar(Self.stripDate(String(line.dropFirst(2))), fact)
                if hit { removed += 1 }
                return !hit
            }
            if kept.count != lines.count { write(n, kept.joined(separator: "\n")) }
        }
        return removed
    }

    /// Bullet facts in a note, without their date suffix.
    static func facts(in text: String) -> [String] {
        text.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }.map { stripDate(String($0.dropFirst(2))) }
    }

    static func stripDate(_ s: String) -> String {
        guard let r = s.range(of: #"\s*\(\d{4}-\d{2}-\d{2}\)\s*$"#, options: .regularExpression) else { return s }
        return String(s[..<r.lowerBound])
    }

    /// Same words, mostly: catches "I like mornings" vs "Likes mornings".
    static func similar(_ a: String, _ b: String) -> Bool {
        let wa = words(a), wb = words(b)
        guard !wa.isEmpty, !wb.isEmpty else { return a.lowercased() == b.lowercased() }
        let overlap = Double(wa.intersection(wb).count) / Double(min(wa.count, wb.count))
        return overlap >= 0.8 && abs(wa.count - wb.count) <= 3
    }

    static let stopWords: Set<String> = ["the", "a", "an", "i", "my", "me", "is", "am", "are", "to", "of", "and", "in", "on", "at", "for", "user", "they", "their", "likes", "like", "with", "be", "it", "that", "this", "do", "does", "has", "have"]

    static func words(_ s: String) -> Set<String> {
        Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 && !stopWords.contains($0) })
    }

    /// Every fact in the vault (journals excluded; they're read separately).
    func memories() -> [Memory] {
        allNotes().filter { $0 != "Home" && !$0.hasPrefix("Journal/") && !$0.hasPrefix("Weekly/") }.flatMap { n in
            Self.facts(in: read(n) ?? "").map { Memory(note: n, text: $0) }
        }
    }

    /// Keyword search: the facts sharing the most words with the query (people and note names count too).
    func keywordSearch(_ query: String, limit: Int) -> [Memory] {
        let q = Self.words(query)
        return memories().map { m -> (Memory, Int) in
            (m, Self.words(m.text + " " + m.note).intersection(q).count)
        }
        .filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// Index note so Obsidian's graph shows every topic hanging off Home.
    func rebuildHome() {
        let all = allNotes()
        let notes = all.filter { $0 != "Home" && !$0.hasPrefix("Journal/") && !$0.hasPrefix("Weekly/") }
        let weeks = all.filter { $0.hasPrefix("Weekly/") }.sorted(by: >).prefix(8)
        let people = notes.filter { $0.hasPrefix("People/") }
        let topics = notes.filter { !$0.hasPrefix("People/") }
        var s = "# Home\n\nThe Timetable assistant's memory. Notes are updated from your chats and your daily journal.\n\n## Topics\n"
        s += topics.map { "- [[\($0)]]" }.joined(separator: "\n") + "\n"
        if !people.isEmpty { s += "\n## People\n" + people.map { "- [[\($0)|\($0.dropFirst(7))]]" }.joined(separator: "\n") + "\n" }
        if !weeks.isEmpty { s += "\n## Weekly reviews\n" + weeks.map { "- [[\($0)|Week of \($0.dropFirst(7))]]" }.joined(separator: "\n") + "\n" }
        s += "\n## Journal\nDaily notes live in `Journal/`; each ends with what Buddy learned that day.\n"
        if read("Home") != s { write("Home", s) }
    }

    // MARK: Journal

    func journalNote(_ dayKey: String) -> String { "Journal/" + dayKey }
    func hasJournal(_ dayKey: String) -> Bool { fm.fileExists(atPath: url(for: journalNote(dayKey)).path) }

    /// The most recent journal entries, newest first.
    func recentJournals(_ n: Int) -> [(String, String)] {
        allNotes().filter { $0.hasPrefix("Journal/") }.sorted(by: >).prefix(n).compactMap { k in
            read(k).map { (String(k.dropFirst(8)), $0) }
        }
    }

    /// Appends a line under "## Chat notes" in today's journal.
    func logChat(_ line: String, dayKey: String) {
        let note = journalNote(dayKey)
        var text = read(note) ?? "# \(dayKey)\n\n"
        if !text.contains("## Chat notes") { text += (text.hasSuffix("\n\n") ? "" : "\n") + "## Chat notes\n" }
        text += "- \(line)\n"
        write(note, text)
    }
}

/// Pulls "Topic :: fact" lines out of the model's memory-extraction reply.
enum MemoryExtraction {
    static func parse(_ reply: String) -> [(topic: String, fact: String)] {
        reply.components(separatedBy: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: .init(charactersIn: "-•*0123456789. "))
            guard let r = line.range(of: "::") else { return nil }
            let topic = line[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
            let fact = line[r.upperBound...].trimmingCharacters(in: .whitespaces)
            guard !topic.isEmpty, fact.count >= 4, fact.uppercased() != "NONE" else { return nil }
            return (topic, fact)
        }
    }
}

/// Planner changes the assistant asked for, one per line, with or without an "ACTION:" prefix:
///   add | sunday | Football 4pm        (day: today, tomorrow, a weekday, or yyyy-MM-dd)
///   remove | saturday | Gym          (or remove | every week | Gym)
///   done | Gym
///   forget | likes mornings
enum AssistantAction: Equatable {
    case add(day: String, title: String)
    /// Add on every matching day from today through `until` (weekdays nil = every day).
    case addRepeat(weekdays: Set<Int>?, until: Date, title: String)
    case remove(day: String, title: String)
    /// Stop it repeating in every week.
    case removeEvery(title: String)
    case done(title: String)
    case forget(String)
    /// Look something up on the web before replying.
    case search(String)
    /// Open an app or website.
    case open(String)
    /// Look for files on the Mac by name or content.
    case find(String)
    /// Hand a bigger job (a document, report, essay, code…) to the Claude app.
    case claude(String)
    /// Bring in the plan Claude wrote for the planner.
    case claudePlan
    /// A reminder in Apple Reminders ("remind me at 6 to call mum").
    case remind(when: String, what: String)
    case focus(minutes: Int, title: String)
    case stopFocus
    /// Run a Shortcut from the Shortcuts app.
    case shortcut(String)
    /// "volume 30", "mute", "louder".
    case volume(String)
    /// "pause the music", "next song".
    case media(String)
    /// A past-paper result: "score | chemistry | 2023 P1 | 72%".
    case score(subject: String, paper: String, score: String, weak: [String])

    static func parse(_ reply: String) -> (text: String, actions: [AssistantAction]) {
        var kept: [String] = [], actions: [AssistantAction] = []
        for line in reply.components(separatedBy: "\n") {
            var t = line.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: .init(charactersIn: "`*-• "))
            if t.uppercased().hasPrefix("ACTION:") { t = String(t.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            let lower = t.lowercased()
            // "weak: organic, equilibrium" on its own line belongs to the score just before it.
            if lower.hasPrefix("weak:"), case .score(let sub, let paper, let score, let weak)? = actions.last {
                let more = t.dropFirst(5).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                actions[actions.count - 1] = .score(subject: sub, paper: paper, score: score, weak: weak + more)
                continue
            }
            guard let verb = ["add", "remove", "done", "forget", "search", "open", "find", "claude", "remind", "focus", "score", "shortcut", "volume", "media", "stopfocus", "claudeplan"].first(where: { lower == $0 || lower.hasPrefix($0 + " ") || lower.hasPrefix($0 + "|") }) else {
                kept.append(line); continue
            }
            let rest = t.dropFirst(verb.count)
            var parts = rest.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.first == "" { parts.removeFirst() }
            // "add | Sunday football 4pm": pull a leading day word out as the day.
            if verb == "add" || verb == "remove", parts.count == 1, let first = parts[0].split(separator: " ").first,
               resolveDay(String(first), now: Date()) != nil {
                parts = [String(first), parts[0].dropFirst(first.count).trimmingCharacters(in: .whitespaces)]
            }
            switch verb {
            case "add" where parts.count >= 2 && !parts[1].isEmpty && parseRepeat(parts[0], now: Date()) != nil:
                let r = parseRepeat(parts[0], now: Date())!
                actions.append(.addRepeat(weekdays: r.weekdays, until: r.until, title: parts[1...].joined(separator: " ")))
            case "add" where parts.count >= 2 && !parts[0].isEmpty && !parts[1].isEmpty:
                actions.append(.add(day: parts[0].lowercased(), title: parts[1...].joined(separator: " ")))
            case "remove" where parts.count >= 2 && !parts[1].isEmpty:
                let d = parts[0].lowercased()
                let title = parts[1...].joined(separator: " ")
                if ["every week", "all weeks", "every", "always", "all", "repeating", "weekly"].contains(d) {
                    actions.append(.removeEvery(title: title))
                } else {
                    actions.append(.remove(day: d, title: title))
                }
            case "done" where !parts.joined().isEmpty: actions.append(.done(title: parts.joined(separator: " ")))
            case "search" where !parts.joined().isEmpty:
                let q = parts.joined(separator: " ")
                if !isAboutOwnPlanner(q) { actions.append(.search(q)) }
            case "claude" where parts.joined().lowercased() == "plan": actions.append(.claudePlan)
            case "claude" where !parts.joined().isEmpty: actions.append(.claude(parts.joined(separator: " | ")))
            case "remind" where parts.count >= 2 && !parts[1].isEmpty:
                actions.append(.remind(when: parts[0], what: parts[1...].joined(separator: " ")))
            case "stopfocus": actions.append(.stopFocus)
            case "claudeplan": actions.append(.claudePlan)
            case "focus" where parts.first?.lowercased() == "stop": actions.append(.stopFocus)
            case "focus" where !parts.joined().isEmpty:
                // One part may be a duration ("45", "30 min", "1 hour"); the rest is the title.
                var minutes = 25, title: [String] = []
                for p in parts {
                    let l = p.lowercased()
                    if let n = Double(l.prefix { $0.isNumber || $0 == "." }), l.range(of: #"^\d+(\.\d+)?\s*(m|min|mins|minutes|h|hr|hrs|hour|hours)?$"#, options: .regularExpression) != nil {
                        minutes = Int(l.contains("h") ? n * 60 : n)
                    } else if !p.isEmpty { title.append(p) }
                }
                actions.append(.focus(minutes: max(1, min(minutes, 240)), title: title.isEmpty ? "Focus" : title.joined(separator: " ")))
            case "shortcut" where !parts.joined().isEmpty: actions.append(.shortcut(parts.joined(separator: " ")))
            case "volume" where !parts.joined().isEmpty: actions.append(.volume(parts.joined(separator: " ")))
            case "media" where !parts.joined().isEmpty: actions.append(.media(parts.joined(separator: " ")))
            case "score" where parts.count >= 3:
                let weak = parts.dropFirst(3).joined(separator: ",").replacingOccurrences(of: #"(?i)^\s*weak\s*:"#, with: "", options: .regularExpression)
                    .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                actions.append(.score(subject: parts[0], paper: parts[1], score: parts[2], weak: weak))
            case "find" where !parts.joined().isEmpty: actions.append(.find(parts.joined(separator: " ")))
            case "open" where !parts.joined().isEmpty: actions.append(.open(parts.joined(separator: " ")))
            case "forget" where !parts.joined().isEmpty:
                var f = parts.joined(separator: " ")
                if f.lowercased().hasPrefix("that ") { f = String(f.dropFirst(5)) }
                actions.append(.forget(f))
            default: kept.append(line)
            }
        }
        return (kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), actions)
    }

    /// True for "searches" that are really about their own day ("what is left to do today"), which the app answers itself.
    static func isAboutOwnPlanner(_ query: String) -> Bool {
        let q = query.lowercased()
        let world = ["weather", "news", "price", "score", "match", "forecast", "rain", "movie", "recipe", "how to", "who ", "where "]
        if world.contains(where: q.contains) { return false }
        return q.range(of: #"\b(my|left|to do|todo|tasks?|schedule|planner|plans?|agenda|homework)\b"#, options: .regularExpression) != nil
    }

    /// "daily until 2026-12-07", "every day", "every monday and thursday until 2026-12-07", "weekdays".
    /// Without an end date it runs for four weeks.
    static func parseRepeat(_ field: String, now: Date) -> (weekdays: Set<Int>?, until: Date)? {
        let cal = TimeZoneConfig.calendar
        let f = field.lowercased()
        let pieces = f.components(separatedBy: " until ")
        let head = pieces[0].trimmingCharacters(in: .whitespaces)
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        var weekdays: Set<Int>?
        if ["daily", "every day", "everyday", "each day"].contains(head) {
            weekdays = nil
        } else if head == "weekdays" || head == "every weekday" {
            weekdays = [2, 3, 4, 5, 6]
        } else if head == "weekends" || head == "every weekend" {
            weekdays = [1, 7]
        } else if head.hasPrefix("every ") {
            let words = head.dropFirst(6).replacingOccurrences(of: ",", with: " ").split(separator: " ").map(String.init)
            let found = words.compactMap { w in names.firstIndex { $0 == w || ($0.hasPrefix(w) && w.count >= 3) }.map { $0 + 1 } }
            guard !found.isEmpty, words.allSatisfy({ w in w == "and" || names.contains { n in n == w || (n.hasPrefix(w) && w.count >= 3) } }) else { return nil }
            weekdays = Set(found)
        } else {
            return nil
        }
        let today = cal.startOfDay(for: now)
        var until = cal.date(byAdding: .day, value: 27, to: today)!
        if pieces.count > 1 {
            let end = pieces[1].trimmingCharacters(in: .whitespaces)
            guard let d = PlannerDay.date(end) ?? resolveDay(end, now: now), d >= today else { return nil }
            until = min(d, cal.date(byAdding: .day, value: 180, to: today)!)
        }
        return (weekdays, until)
    }

    /// "today", "tomorrow", "sunday"/"next sunday" (the next one, today counts), or "yyyy-MM-dd".
    static func resolveDay(_ word: String, now: Date) -> Date? {
        let cal = TimeZoneConfig.calendar
        let w = word.lowercased().replacingOccurrences(of: "next ", with: "").replacingOccurrences(of: "this ", with: "")
            .trimmingCharacters(in: .whitespaces)
        if let d = PlannerDay.date(w) { return d }
        let today = cal.startOfDay(for: now)
        if w == "today" { return today }
        if w == "tomorrow" { return cal.date(byAdding: .day, value: 1, to: today) }
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        guard let i = names.firstIndex(where: { $0 == w || $0.prefix(3) == w.prefix(3) && w.count >= 3 }) else { return nil }
        var diff = (i + 1 - cal.component(.weekday, from: today) + 7) % 7
        // "next sunday" said on a Sunday means a week away, not today.
        if diff == 0, word.lowercased().contains("next") { diff = 7 }
        return cal.date(byAdding: .day, value: diff, to: today)
    }
}
