import Foundation

/// "send me the Q3 report", "get my CV pdf", "find the logo file": finds files with Spotlight.
enum FileFinder {
    /// The words to search for, if the message asks for a file.
    static func wanted(in message: String) -> String? {
        let s = message.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let starts = ["send me ", "get me ", "find me ", "find ", "fetch ", "give me ", "share "]
        guard let start = starts.first(where: { s.hasPrefix($0) }) else { return nil }
        var rest = String(s.dropFirst(start.count))
        // Only a file request when it actually sounds like one: "find me hotels under 50k" is a web question.
        let fileWords = ["file", "document", "doc", "pdf", "photo", "image", "picture", "screenshot", "slides", "spreadsheet",
                         "excel", "word", "folder", "cv", "resume", "report", "on my laptop", "on my mac", "from my laptop", "from my mac"]
        let words = Set(rest.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        let hasFileWord = fileWords.contains { $0.contains(" ") ? rest.contains($0) : words.contains($0) || words.contains($0 + "s") }
        let hasExtension = rest.range(of: #"\.[a-z0-9]{2,5}\b"#, options: .regularExpression) != nil
        let mine = rest.hasPrefix("my ") || rest.hasPrefix("the ")
        let webby = ["hotel", "hotels", "flight", "flights", "restaurant", "restaurants", "price", "prices", "cheap", "under",
                     "near", "best", "buy", "deal", "deals", "news", "weather", "places", "things", "ideas", "lkr", "rs", "usd",
                     "some", "online", "website", "videos", "song", "songs"]
        guard !webby.contains(where: { words.contains($0) }) || hasExtension else { return nil }
        guard hasFileWord || hasExtension || mine else { return nil }
        for w in ["the ", "my ", "a ", "that ", "this "] where rest.hasPrefix(w) { rest = String(rest.dropFirst(w.count)) }
        for w in [" file", " document", " doc", " from my laptop", " from my mac", " on my laptop", " on my mac", " please"] {
            rest = rest.replacingOccurrences(of: w, with: "")
        }
        rest = rest.trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : rest
    }

    static let kinds: [String: String] = ["pdf": "pdf", "photo": "public.image", "image": "public.image", "picture": "public.image",
                                          "word": "docx", "slides": "pptx", "spreadsheet": "xlsx", "excel": "xlsx"]

    /// Best matches in your home folder: the more of your words in the file's name (then its folders), the better.
    static func search(_ words: String, limit: Int = 5) -> [URL] {
        var terms = words.split(separator: " ").map { String($0).replacingOccurrences(of: "\"", with: "") }
        var ext: String?
        if let k = terms.first(where: { kinds[$0] != nil }) { ext = kinds[k]; terms.removeAll { $0 == k } }
        terms = terms.filter { $0.count > 1 && !["for", "and", "with", "from", "of", "to", "in", "on"].contains($0) }
        guard !terms.isEmpty else { return [] }
        let any = "(" + terms.map { "kMDItemFSName == \"*\($0)*\"cd" }.joined(separator: " || ") + ")"
        var parts = [any, "kMDItemContentType != \"public.folder\""]
        if let ext { parts.append(ext.contains(".") ? "kMDItemContentTypeTree == \"\(ext)\"" : "kMDItemFSName == \"*.\(ext)\"cd") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["-onlyin", NSHomeDirectory(), parts.joined(separator: " && ")]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
        guard (try? p.run()) != nil else { return [] }
        let out = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        let skip = ["/Library/", "/.", "/node_modules/", "/build/", "/DerivedData/"]
        var urls = String(decoding: out, as: UTF8.self).split(separator: "\n").prefix(3000).map { URL(fileURLWithPath: String($0)) }
            .filter { u in !skip.contains { u.path.contains($0) } }
        if urls.isEmpty { urls = scan(terms: terms, ext: ext) }
        func score(_ u: URL) -> Int {
            let name = u.lastPathComponent.lowercased(), dir = u.deletingLastPathComponent().path.lowercased()
            return terms.reduce(0) { $0 + (name.contains($1) ? 3 : fuzzy($1, name) ? 2 : dir.contains($1) ? 1 : 0) }
        }
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        let scored = urls.map { ($0, score($0)) }
        guard let top = scored.map(\.1).max(), top > 0 else { return [] }
        // Keep only the best-scoring files, newest first.
        return Array(scored.filter { $0.1 == top }.map(\.0).sorted { date($0) > date($1) }.prefix(limit))
    }

    /// "resme" matches "Resume.pdf": a word in the name within one slip (two for long words).
    static func fuzzy(_ term: String, _ name: String) -> Bool {
        guard term.count >= 4 else { return false }
        let limit = term.count >= 7 ? 2 : 1
        return TypoFixer.words(name).contains { abs($0.count - term.count) <= limit && TypoFixer.distance($0, term) <= limit }
    }

    /// When Spotlight has nothing: look through Desktop, Documents and Downloads directly.
    static func scan(terms: [String], ext: String?) -> [URL] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var out: [URL] = []; var seen = 0
        for folder in ["Desktop", "Documents", "Downloads"] {
            guard let e = fm.enumerator(at: home.appendingPathComponent(folder), includingPropertiesForKeys: [.isRegularFileKey],
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let u as URL in e {
                seen += 1; if seen > 40_000 { return out }
                if ["node_modules", "build", "DerivedData", ".git"].contains(u.lastPathComponent) { e.skipDescendants(); continue }
                let name = u.lastPathComponent.lowercased()
                guard terms.contains(where: { name.contains($0) || fuzzy($0, name) }) else { continue }
                if let ext, !ext.contains("."), u.pathExtension.lowercased() != ext { continue }
                if (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { out.append(u) }
            }
        }
        return out
    }
}
