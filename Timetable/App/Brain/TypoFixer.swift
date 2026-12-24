import AppKit
import Foundation

/// Fixes typos before Buddy reads a message: "opne my documnets folded" → "open my documents folder".
/// Only corrects towards words Buddy knows (commands, your folders, apps, file names, tasks), so names aren't mangled.
enum TypoFixer {
    struct Fix: Equatable { let from: String; let to: String; let sure: Bool }
    struct Result { let text: String; let fixes: [Fix]; var unsure: [Fix] { fixes.filter { !$0.sure } } }

    /// Words Buddy acts on. Real-English typos ("folded" for "folder") only get fixed towards these.
    static let commandWords: Set<String> = [
        "open", "show", "send", "find", "get", "give", "fetch", "share", "make", "write", "create", "draft", "add", "remove", "delete",
        "move", "tick", "mark", "folder", "folders", "file", "files", "document", "documents", "desktop", "downloads", "pictures",
        "photos", "photo", "image", "picture", "music", "movies", "applications", "poster", "letter", "graphic", "logo", "report",
        "essay", "presentation", "slides", "spreadsheet", "today", "tomorrow", "tonight", "morning", "afternoon", "evening",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "week", "weekend", "schedule", "planner",
        "task", "tasks", "class", "lesson", "homework", "remind", "reminder", "claude", "buddy", "laptop", "please", "notifications",
        "messages", "whatsapp", "telegram", "gmail", "instagram", "calendar", "timetable", "focus", "minutes", "hours", "what", "when",
    ]
    /// Real words that are usually a slip for a command word in these positions.
    static let anchors: Set<String> = ["folder", "file", "files", "documents", "desktop", "downloads", "send", "open", "poster", "letter"]

    private static var learned: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "typoLearned") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "typoLearned") }
    }
    private static var never: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "typoNever") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "typoNever") }
    }
    /// "Did you mean" answered yes: fix this word silently from now on.
    static func learn(_ f: Fix) { var l = learned; l[f.from] = f.to; learned = l }
    /// Answered no: leave this word alone from now on.
    static func reject(_ f: Fix) { var n = never; n.insert(f.from); never = n }

    // Your own words (folders, apps, files, tasks), refreshed every 10 minutes.
    @MainActor private static var cache: (at: Date, words: Set<String>) = (.distantPast, [])
    @MainActor static func vocabulary(extra: [String]) -> Set<String> {
        if Date().timeIntervalSince(cache.at) > 600 {
            var w = Set<String>()
            let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser
            let dirs = [home, home.appendingPathComponent("Documents"), home.appendingPathComponent("Desktop"),
                        home.appendingPathComponent("Downloads"), URL(fileURLWithPath: "/Applications")]
            for d in dirs {
                for u in (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] {
                    w.formUnion(words(u.deletingPathExtension().lastPathComponent).filter { $0.count >= 4 })
                }
            }
            cache = (Date(), w)
        }
        return cache.words.union(commandWords).union(extra.flatMap { words($0) })
    }

    static func words(_ s: String) -> [String] {
        s.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { $0.count >= 3 }
    }

    static func fix(_ text: String, vocabulary: Set<String>) -> Result {
        let checker = NSSpellChecker.shared
        let learned = learned, never = never
        var out = text, fixes: [Fix] = []
        let tokens = text.components(separatedBy: CharacterSet.letters.inverted).filter { $0.count >= 3 }
        for (i, raw) in tokens.enumerated() {
            let w = raw.lowercased()
            guard !vocabulary.contains(w), !never.contains(w) else { continue }
            var pick: Fix?
            if let to = learned[w] {
                pick = Fix(from: w, to: to, sure: true)
            } else {
                let isEnglish = checker.checkSpelling(of: w, startingAt: 0, language: "en", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
                let limit = w.count >= 7 ? 2 : 1
                let pool = isEnglish ? anchors : vocabulary
                let near = pool.map { ($0, distance(w, $0)) }.filter { $0.1 <= limit && abs($0.0.count - w.count) <= limit }
                    .sorted { $0.1 != $1.1 ? $0.1 < $1.1 : (commandWords.contains($0.0) && !commandWords.contains($1.0)) }
                guard let best = near.first else { continue }
                let tie = near.count > 1 && near[1].1 == best.1 && !commandWords.contains(best.0)
                if isEnglish {
                    // "folded" → "folder" only right after a place or "the/my": "my documents folded".
                    let prev = i > 0 ? tokens[i - 1].lowercased() : ""
                    guard ["the", "my", "this", "that", "documents", "desktop", "downloads", "pictures", "music", "send", "open"].contains(prev)
                            || best.0 == "folder" && prev.count > 2
                            || i == 0 && ["send", "open"].contains(best.0) else { continue }
                    pick = Fix(from: w, to: best.0, sure: best.1 == 1 && !tie && vocabulary.contains(prev))
                } else {
                    pick = Fix(from: w, to: best.0, sure: best.1 == 1 && !tie)
                }
            }
            if let f = pick {
                fixes.append(f)
                out = out.replacingOccurrences(of: "\\b\(NSRegularExpression.escapedPattern(for: raw))\\b", with: match(case: raw, f.to),
                                               options: .regularExpression)
            }
        }
        return Result(text: out, fixes: fixes)
    }

    private static func match(case raw: String, _ to: String) -> String {
        raw.first?.isUppercase == true ? to.prefix(1).uppercased() + to.dropFirst() : to
    }

    /// Damerau–Levenshtein (a swap like "opne" counts as one slip).
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }; if b.isEmpty { return a.count }
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }; for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count { for j in 1...b.count {
            let c = a[i - 1] == b[j - 1] ? 0 : 1
            d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + c)
            if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
        } }
        return d[a.count][b.count]
    }
}

/// "open my documents folder", "show the Projects folder": opens it in Finder, or lists it when you're on your phone.
enum FolderOpener {
    static func wanted(in message: String) -> String? {
        let s = message.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let bare = #"^(?:please\s+)?(?:open|show|go to|show me|what'?s in)\s+(?:up\s+)?(?:my\s+|the\s+)?(documents|desktop|downloads|pictures|music|movies)$"#
        if let m = s.range(of: bare, options: .regularExpression) {
            return String(s[m]).components(separatedBy: " ").last
        }
        guard s.range(of: #"^(?:please\s+)?(?:open|show|go to|show me|what'?s in)\s+(?:up\s+)?(?:my\s+|the\s+)?(.+?)\s+folder$"#,
                      options: .regularExpression) != nil else { return nil }
        return s.replacingOccurrences(of: #"^(?:please\s+)?(?:open|show|go to|show me|what'?s in)\s+(?:up\s+)?(?:my\s+|the\s+)?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+folder$"#, with: "", options: .regularExpression)
    }

    /// Finds the folder by name (typos allowed) in your home, Documents, Desktop and Downloads.
    static func find(_ name: String) -> URL? {
        let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser
        let want = name.lowercased()
        var best: (URL, Int)?
        for d in [home, home.appendingPathComponent("Documents"), home.appendingPathComponent("Desktop"), home.appendingPathComponent("Downloads")] {
            for u in (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [] {
                guard (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                let n = u.lastPathComponent.lowercased()
                let dist = n == want ? 0 : n.contains(want) || want.contains(n) ? 1 : TypoFixer.distance(n, want) + 1
                if dist <= max(2, want.count / 4), best == nil || dist < best!.1 { best = (u, dist) }
            }
        }
        return best?.0
    }
}
