import AppKit
import Foundation
import UserNotifications

/// "Keep checking until X and let me know": for anything Buddy can look up on the web
/// (stock, prices, release dates, results, openings…). Buddy works out what to look for, checks
/// regularly, tells you the moment it happens and checks at 6 AM and 6 PM every day until then.
@MainActor
final class Watches {
    static let shared = Watches()

    struct Watch: Codable, Equatable, Identifiable {
        var id = UUID()
        var request: String          // what you asked, in your words
        var label: String            // short name, e.g. "PS5 Pro back in stock at Abans"
        var search: String           // web search to run
        var url: String?             // a page to read directly, if there's an obvious one
        var condition: String        // what counts as "it happened"
        var created = Date()
        var lastCheck: Date?
        var lastDailyNote = ""
        var lastSummary = ""
    }

    private let key = "buddyWatches"
    private(set) var watches: [Watch] = []
    private var timer: Timer?
    weak var assistant: Assistant?
    private let maxAge: TimeInterval = 90 * 86400  // give up after 90 days (and say so)

    init() {
        if let d = UserDefaults.standard.data(forKey: key), let w = try? JSONDecoder().decode([Watch].self, from: d) { watches = w }
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { _ in
            Task { @MainActor in await Watches.shared.tick() }
        }
        timer?.tolerance = 120
        Task { try? await Task.sleep(for: .seconds(40)); await tick() }
    }

    private func save() { if let d = try? JSONEncoder().encode(watches) { UserDefaults.standard.set(d, forKey: key) } }

    // MARK: Understanding the request

    /// "Keep checking…", "let me know when…", "tell me once … is available", "check every day until…".
    nonisolated static func isWatchRequest(_ q: String) -> Bool {
        let l = q.lowercased()
        let patterns = [
            #"\bkeep (on )?(checking|looking|an eye|watching|tracking|track)\b"#,
            #"\b(let me know|tell me|notify me|alert me|ping me|inform me|message me|call me)\b.*\b(when|once|if|as soon as|the moment)\b"#,
            #"\b(check|look)\b.*\b(every ?day|daily|every (morning|night|few hours|hour)|regularly)\b"#,
            #"\buntil\b.*\b(available|in stock|back|out|released|open|opens|announced|drops?|cheaper|below|under|on sale)\b"#,
            #"\bwatch (for|out for)\b"#,
            #"\b(inform|update) me (daily|every ?day)\b"#,
        ]
        return patterns.contains { l.range(of: $0, options: .regularExpression) != nil }
    }

    nonisolated static func isListRequest(_ q: String) -> Bool {
        q.lowercased().range(of: #"\bwhat (are you|r u) (watching|checking|keeping an eye on|tracking)\b|\b(my|your) watch ?list\b"#, options: .regularExpression) != nil
    }

    nonisolated static func isStopRequest(_ q: String) -> Bool {
        q.lowercased().range(of: #"\b(stop|cancel|quit|don'?t keep) (checking|watching|looking|tracking)\b"#, options: .regularExpression) != nil
    }

    // MARK: Chat entry point

    func handle(_ q: String) async -> (text: String, choices: [String]) {
        if Self.isListRequest(q) {
            let g = watches.map { "• \($0.label)" + ($0.lastSummary.isEmpty ? "" : " (last check: \($0.lastSummary))") }
            let all = g
            return (all.isEmpty ? "I'm not keeping an eye on anything right now." : "I'm keeping an eye on:\n" + all.joined(separator: "\n"), [])
        }
        if Self.isStopRequest(q) {
            let l = q.lowercased()
            let hit = watches.filter { w in w.label.lowercased().split(separator: " ").filter { $0.count > 3 }.contains { l.contains($0) } }
            if hit.isEmpty, watches.count == 1 || l.contains("everything") || l.contains("all") {
                let n = watches.count; watches = []; save()
                return (n == 0 ? "I'm not watching anything right now." : "OK, I've stopped checking.", [])
            }
            guard !hit.isEmpty else {
                return ("Which one should I stop?", watches.map { "Stop checking \($0.label)" })
            }
            watches.removeAll { hit.contains($0) }; save()
            return ("OK, I've stopped checking \(hit.map(\.label).joined(separator: " and ")).", [])
        }
        guard CloudModel.ready else {
            return ("I need the cloud model (a Groq key in Settings) to keep an eye on things like that.", [])
        }
        guard var w = await plan(q) else {
            return ("I didn't quite get what to look out for. Could you say it another way, like “let me know when X is available”?", [])
        }
        let r = await check(w)
        w.lastCheck = Date()
        if let r, r.met {
            pendingOpen = r.link.flatMap(URL.init(string:))
            return ("Good news: \(r.summary)" + (pendingOpen != nil ? "\n\nOpen it in your browser?" : ""), pendingOpen != nil ? ["Open it", "Not now"] : [])
        }
        w.lastSummary = r?.summary ?? ""
        w.lastDailyNote = Self.slot()
        watches.append(w); save()
        CheckWaker.shared.scheduleWakes()
        let now = r.map { "Right now: \($0.summary)\n\n" } ?? ""
        return (now + "I'll check on “\(w.label)” every day at 6 AM and 6 PM and tell you what I find each time, until it happens.", [])
    }

    // MARK: Checking

    func tick() async {
        let now = Self.slot()
        for w in watches where w.lastDailyNote != now {
            if Date().timeIntervalSince(w.created) > maxAge {
                drop(w); announce("Stopped watching", "I checked “\(w.label)” for 90 days without luck, so I've stopped. Ask me again if you still want it."); continue
            }
            guard let r = await check(w) else { continue }
            var u = w; u.lastCheck = Date(); u.lastSummary = r.summary; u.lastDailyNote = now
            if r.met {
                drop(w)
                pendingOpen = r.link.flatMap(URL.init(string:))
                announce("It's happened: \(w.label)", r.summary, ask: pendingOpen != nil)
                continue
            }
            announce("\(now.hasSuffix("am") ? "Morning" : "Evening") check: \(w.label)", "Not yet. \(r.summary) I'll check again at \(now.hasSuffix("am") ? "6 PM" : "6 AM").")
            if let i = watches.firstIndex(where: { $0.id == w.id }) { watches[i] = u; save() }
        }
    }

    private func drop(_ w: Watch) { watches.removeAll { $0.id == w.id }; save() }

    /// Booking/product page waiting for your OK.
    var pendingOpen: URL?

    func answer(_ q: String) -> String? {
        guard let url = pendingOpen else { return nil }
        let l = q.lowercased()
        if l.hasPrefix("open") || l.hasPrefix("yes") || l == "ok" || l == "sure" {
            pendingOpen = nil; NSWorkspace.shared.open(url); return "Opened it in your browser."
        }
        if l.hasPrefix("not now") || l.hasPrefix("no") { pendingOpen = nil; return "OK. It's at \(url.absoluteString) if you want it later." }
        return nil
    }

    private func announce(_ title: String, _ body: String, ask: Bool = false) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default; c.threadIdentifier = "watches"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        assistant?.say("\(title)\n\(body)" + (ask ? "\n\nOpen it in your browser?" : ""), choices: ask ? ["Open it", "Not now"] : [])
    }

    // MARK: Thinking (cloud model + web)

    /// Turns your words into what to search for and what counts as success.
    private func plan(_ q: String) async -> Watch? {
        let today = Date().formatted(.dateTime.weekday(.wide).day().month(.wide).year())
        let prompt = """
        Today is \(today). The user asked their assistant to keep checking something on the web and tell them when it happens:
        "\(q)"
        Reply with ONLY a JSON object:
        {"label": short description of what to watch (max 8 words),
         "search": a web search query that would show the current state,
         "url": the single most relevant official page if you are confident of its exact address, else "",
         "condition": one sentence: exactly what must be true to tell the user it happened}
        """
        guard let text = try? await CloudModel.chat(messages: [.init(role: "user", content: prompt)], temperature: 0.1, maxTokens: 300),
              let j = Self.json(text),
              let label = j["label"] as? String, let search = j["search"] as? String, let cond = j["condition"] as? String,
              !label.isEmpty, !search.isEmpty else { return nil }
        let url = (j["url"] as? String).flatMap { $0.hasPrefix("http") ? $0 : nil }
        return Watch(request: q, label: label, search: search, url: url, condition: cond)
    }

    /// Looks at the web now and judges whether the condition is met.
    func check(_ w: Watch) async -> (met: Bool, summary: String, link: String?)? {
        var evidence = ""
        if let u = w.url.flatMap(URL.init(string:)), let t = await WebTools.pageText(u, maxChars: 4000) {
            evidence += "Page \(u.absoluteString):\n\(t)\n\n"
        }
        if let c = await WebTools.context(for: w.search) { evidence += c }
        guard !evidence.isEmpty else { return nil }
        let today = Date().formatted(.dateTime.weekday(.wide).day().month(.wide).year())
        let prompt = """
        Today is \(today). Decide from the evidence below whether this is now true:
        CONDITION: \(w.condition)
        (The user's original request: "\(w.request)")
        Only say met=true if the evidence clearly and currently shows it. Old news, rumours, "coming soon", other dates/places or other products don't count.
        Reply with ONLY a JSON object: {"met": true or false, "summary": one or two plain sentences on the current state, with prices/dates if shown, "link": the best URL from the evidence to act on, or ""}

        EVIDENCE:
        \(evidence.prefix(9000))
        """
        guard let text = try? await CloudModel.chat(messages: [.init(role: "user", content: prompt)], temperature: 0, maxTokens: 300),
              let j = Self.json(text) else { return nil }
        let met = (j["met"] as? Bool) ?? ((j["met"] as? String)?.lowercased() == "true")
        let link = (j["link"] as? String).flatMap { $0.hasPrefix("http") ? $0 : nil }
        return (met, (j["summary"] as? String) ?? "", link)
    }

    nonisolated static func json(_ text: String) -> [String: Any]? {
        guard let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}"), a < b else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text[a...b].utf8)) as? [String: Any]
    }

    /// Morning/evening slot key, so daily notes go out at most twice a day.
    nonisolated static func slot(_ d: Date = Date()) -> String {
        let cal = Calendar.current
        let h = cal.component(.hour, from: d)
        let day = h < 6 ? cal.date(byAdding: .day, value: -1, to: d)! : d
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: day) + (h >= 6 && h < 18 ? "-am" : "-pm")
    }
}
