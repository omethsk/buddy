import EventKit
import Foundation

/// Once a day, at the time set in Settings, Buddy looks over what you did on the Mac that day and writes down what it
/// learns about you. Everything is read locally and only the on-device model sees it; nothing goes to the cloud.
///
/// What it looks at: time per app and which hours you were active, files you created or changed, what you downloaded,
/// sites you visited (Chrome, Arc, Brave, Edge and, with Full Disk Access, Safari) and today's calendar events.
enum MacStudy {
    struct Snapshot: Sendable {
        var lines: [String] = []
        var isEmpty: Bool { lines.isEmpty }
        var text: String { lines.joined(separator: "\n") }
    }

    // MARK: Gathering

    /// Everything except the screen-time numbers (passed in), gathered off the main thread.
    static func gather(day: Date, apps: [(String, Double)], hours: [Int: Double], activeSeconds: Double) async -> Snapshot {
        let cal = TimeZoneConfig.calendar
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start)!
        var s = Snapshot()

        if activeSeconds > 0 {
            s.lines.append("## Time on the Mac")
            s.lines.append("- Active: \(TimeFormat.hm(activeSeconds))")
            if !apps.isEmpty {
                s.lines.append("- Apps: " + apps.prefix(10).map { "\($0.0) \(TimeFormat.hm($0.1))" }.joined(separator: ", "))
            }
            if let first = hours.keys.min(), let last = hours.keys.max() {
                let busiest = hours.sorted { $0.value > $1.value }.prefix(3).map { hourLabel($0.key) }
                s.lines.append("- Active from about \(hourLabel(first)) to \(hourLabel(last + 1)); busiest: \(busiest.joined(separator: ", "))")
            }
        }

        let (files, downloads) = await Task.detached { (Self.changedFiles(since: start), Self.downloads(since: start)) }.value
        if !files.isEmpty {
            s.lines.append("\n## Files worked on")
            let byFolder = Dictionary(grouping: files) { $0.deletingLastPathComponent().path(percentEncoded: false) }
            for (folder, items) in byFolder.sorted(by: { $0.value.count > $1.value.count }).prefix(8) {
                let names = items.prefix(6).map(\.lastPathComponent).joined(separator: ", ")
                s.lines.append("- \(tilde(folder)): \(names)\(items.count > 6 ? " (+\(items.count - 6) more)" : "")")
            }
        }
        if !downloads.isEmpty {
            s.lines.append("\n## Downloaded")
            s.lines.append("- " + downloads.prefix(12).joined(separator: ", "))
        }

        let sites = await Task.detached { browsing(from: start, to: end) }.value
        if !sites.isEmpty {
            s.lines.append("\n## Sites visited")
            s.lines.append("- " + sites.prefix(15).map { "\($0.0) (\($0.1)×)" }.joined(separator: ", "))
        }

        let events = await calendarEvents(from: start, to: end)
        if !events.isEmpty {
            s.lines.append("\n## Calendar")
            s.lines += events.map { "- " + $0 }
        }
        return s
    }

    private static func hourLabel(_ h: Int) -> String {
        let h = (h + 24) % 24
        return h == 0 ? "12am" : h < 12 ? "\(h)am" : h == 12 ? "12pm" : "\(h - 12)pm"
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
    private static func tilde(_ p: String) -> String { p.hasPrefix(home) ? "~/" + p.dropFirst(home.count) : p }

    /// Files you changed today in your own folders (not app data, code build output or hidden files).
    nonisolated static func changedFiles(since start: Date) -> [URL] {
        let fmt = ISO8601DateFormatter()
        let query = "kMDItemFSContentChangeDate >= $time.iso(\(fmt.string(from: start))) && kMDItemContentTypeTree != public.folder"
        let roots = ["Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music"].map { home + $0 }
        var out: [URL] = []
        for root in roots where FileManager.default.fileExists(atPath: root) {
            out += run("/usr/bin/mdfind", ["-onlyin", root, query]).split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
        }
        let skip = ["/.", "/build/", "/node_modules/", "/DerivedData/", "/.git/", "/Pods/", ".xcodeproj", ".xcassets", ".jks", "/__pycache__/", "/venv/", "/.gradle/"]
        return out.filter { u in
            let p = u.path(percentEncoded: false)
            return !skip.contains { p.contains($0) } && !u.lastPathComponent.hasPrefix(".")
        }
        .prefix(300).map { $0 }
    }

    nonisolated static func downloads(since start: Date) -> [String] {
        let dir = URL(fileURLWithPath: home + "Downloads")
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.addedToDirectoryDateKey], options: .skipsHiddenFiles)) ?? []
        return items.filter { ((try? $0.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate) ?? .distantPast) >= start }
            .map(\.lastPathComponent)
    }

    /// Visits per site today from the browsers' own history files (read from a copy, so the browser is never touched).
    nonisolated static func browsing(from start: Date, to end: Date) -> [(String, Int)] {
        let support = home + "Library/Application Support/"
        let chromium = ["Google/Chrome", "Arc/User Data", "BraveSoftware/Brave-Browser", "Microsoft Edge", "Vivaldi"]
        var counts: [String: Int] = [:]
        // Chromium stores microseconds since 1601.
        let c0 = Int64((start.timeIntervalSince1970 + 11_644_473_600) * 1_000_000)
        let c1 = Int64((end.timeIntervalSince1970 + 11_644_473_600) * 1_000_000)
        for b in chromium {
            let base = support + b
            guard let profiles = try? FileManager.default.contentsOfDirectory(atPath: base) else { continue }
            for p in profiles where p == "Default" || p.hasPrefix("Profile ") {
                let db = "\(base)/\(p)/History"
                for url in query(db, "SELECT u.url FROM visits v JOIN urls u ON u.id = v.url WHERE v.visit_time >= \(c0) AND v.visit_time < \(c1);") {
                    if let h = host(url) { counts[h, default: 0] += 1 }
                }
            }
        }
        // Safari (needs Full Disk Access; silently skipped otherwise). Seconds since 2001.
        let s0 = start.timeIntervalSinceReferenceDate, s1 = end.timeIntervalSinceReferenceDate
        for url in query(home + "Library/Safari/History.db",
                         "SELECT i.url FROM history_visits v JOIN history_items i ON i.id = v.history_item WHERE v.visit_time >= \(s0) AND v.visit_time < \(s1);") {
            if let h = host(url) { counts[h, default: 0] += 1 }
        }
        return counts.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
    }

    private nonisolated static func host(_ s: String) -> String? {
        guard let h = URL(string: s)?.host(), !h.isEmpty, h != "localhost", !h.hasPrefix("127.") else { return nil }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    private nonisolated static func query(_ db: String, _ sql: String) -> [String] {
        guard FileManager.default.isReadableFile(atPath: db) else { return [] }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("buddy-hist-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard (try? FileManager.default.copyItem(at: URL(fileURLWithPath: db), to: tmp)) != nil else { return [] }
        return run("/usr/bin/sqlite3", ["-readonly", tmp.path(percentEncoded: false), sql]).split(separator: "\n").map(String.init)
    }

    private nonisolated static func run(_ exe: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    @MainActor private static func calendarEvents(from start: Date, to end: Date) async -> [String] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let store = EKEventStore()
        let fmt = Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).hour().minute()
        return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .prefix(12).map { $0.isAllDay ? "\($0.title ?? "") (all day)" : "\($0.startDate.formatted(fmt)) \($0.title ?? "")" }
    }

    // MARK: Prompt

    static func prompt(day: String, snapshot: Snapshot, journal: String, known: String) -> String {
        """
        Below is what the user did on their Mac on \(day): apps and hours, files they worked on, downloads, sites and \
        calendar, plus their planner journal. Work out lasting things it shows about them: what they study or work on, \
        projects, tools they rely on, interests, daily rhythm (when they start, peak, stop), habits (good and bad), \
        and anything that changed from usual. Be specific (name the project, subject or site) but never record \
        passwords, private message contents or anything embarrassing. Skip anything already known. \
        Write each as a short third-person sentence.
        Output one per line exactly as: Topic :: fact
        Topics: About me, Work, Studies, Projects, Interests, Routines, Habits, Tools, Goals, or "Person: Name".
        If nothing new, output NONE.

        Already known:
        \(known)

        Mac activity:
        \(snapshot.text.prefix(3500))

        Planner journal:
        \(journal.prefix(1200))
        """
    }
}

extension MacStudy {
    /// "study my mac", "learn about me from today", "analyse my day".
    static func wantsStudy(_ q: String) -> Bool {
        let l = q.lowercased()
        return ["study my mac", "analyse my mac", "analyze my mac", "analyse my day", "analyze my day", "learn from my mac",
                "learn from today", "learn about me from today", "what did i do today on my mac"].contains { l.contains($0) }
    }
}
