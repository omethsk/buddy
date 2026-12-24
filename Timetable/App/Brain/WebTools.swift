import AppKit
import Foundation

/// The assistant's reach beyond the planner: web search (DuckDuckGo, no key needed) and opening apps or websites.
enum WebTools {
    struct Result { let title: String; let snippet: String; let url: URL }

    private static let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    static func search(_ query: String, limit: Int = 5) async -> [Result] {
        var c = URLComponents(string: "https://html.duckduckgo.com/html/")!
        c.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = c.url, let page = await fetch(url) else { return [] }
        let pattern = #"class="result__a" href="([^"]+)"[^>]*>(.*?)</a>.*?class="result__snippet"[^>]*>(.*?)</a>"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        let ns = page as NSString
        return re.matches(in: page, range: NSRange(location: 0, length: ns.length)).prefix(limit).compactMap { m in
            let raw = ns.substring(with: m.range(at: 1))
            // DuckDuckGo wraps links as //duckduckgo.com/l/?uddg=<real url>
            let real = URLComponents(string: raw.hasPrefix("//") ? "https:" + raw : raw)?
                .queryItems?.first { $0.name == "uddg" }?.value ?? raw
            guard let u = URL(string: real), u.scheme?.hasPrefix("http") == true else { return nil }
            return Result(title: plain(ns.substring(with: m.range(at: 2))), snippet: plain(ns.substring(with: m.range(at: 3))), url: u)
        }
    }

    /// Readable text of a page, trimmed for a small model's context.
    static func pageText(_ url: URL, maxChars: Int = 2500) async -> String? {
        guard var html = await fetch(url) else { return nil }
        for tag in ["script", "style", "noscript", "svg", "header", "footer", "nav"] {
            html = html.replacingOccurrences(of: "<\(tag)[^>]*>.*?</\(tag)>", with: " ", options: [.regularExpression, .caseInsensitive])
        }
        let text = plain(html)
        return text.count > 200 ? String(text.prefix(maxChars)) : nil
    }

    /// Search results plus the top page's text, formatted for the reply prompt.
    static func context(for query: String) async -> String? {
        let results = await search(query)
        guard !results.isEmpty else { return nil }
        var s = "Web results for \"\(query)\":\n" + results.enumerated().map { i, r in
            "\(i + 1). \(r.title) — \(r.snippet) (\(r.url.host() ?? ""))"
        }.joined(separator: "\n")
        if let top = await pageText(results[0].url) { s += "\n\nFrom \(results[0].url.host() ?? "the top result"):\n" + top }
        return s
    }

    private static func fetch(_ url: URL) async -> String? {
        var r = URLRequest(url: url, timeoutInterval: 12)
        r.setValue(agent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: r),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    private static func plain(_ html: String) -> String {
        let noTags = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let decoded = (try? NSAttributedString(data: Data(noTags.utf8), options: [.documentType: NSAttributedString.DocumentType.html,
                                                                                    .characterEncoding: String.Encoding.utf8.rawValue],
                                               documentAttributes: nil).string) ?? noTags
        return decoded.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    // MARK: Files on the Mac

    /// The real home folder (not the sandbox container).
    static let home = NSHomeDirectory().components(separatedBy: "/Library/Containers").first!

    /// Spotlight search of the Mac for files whose name (or text) matches.
    @MainActor static func findFiles(_ query: String, limit: Int = 8) async -> [URL] {
        let q = NSMetadataQuery()
        q.searchScopes = [NSMetadataQueryLocalComputerScope]
        let words = query.replacingOccurrences(of: "\"", with: "").split(separator: " ").map { "(kMDItemDisplayName == \"*\($0)*\"cd || kMDItemTextContent == \"\($0)\"cd)" }
        guard !words.isEmpty else { return [] }
        q.predicate = NSPredicate(fromMetadataQueryString: words.joined(separator: " && "))
        q.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemFSContentChangeDateKey, ascending: false)]
        return await withCheckedContinuation { cont in
            var token: NSObjectProtocol?
            var finished = false
            func finish() {
                guard !finished else { return }
                finished = true
                q.stop()
                if let token { NotificationCenter.default.removeObserver(token) }
                let urls = (0..<q.resultCount).compactMap { (q.result(at: $0) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String }
                    .filter { !$0.contains("/Library/") && !$0.contains("/.") }
                    .prefix(limit).map { URL(fileURLWithPath: $0) }
                cont.resume(returning: Array(urls))
            }
            token = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { _ in
                MainActor.assumeIsolated { finish() }
            }
            q.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { MainActor.assumeIsolated { finish() } }
        }
    }

    // MARK: Opening things

    /// Opens a website ("youtube.com", a full URL) or an app by name ("spotify"). Returns what was opened.
    @MainActor static func open(_ target: String) -> String? {
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "\"'")))
        if t.hasPrefix("/") || t.hasPrefix("~") {
            let path = t.hasPrefix("~") ? home + t.dropFirst() : t
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
            return (path as NSString).lastPathComponent
        }
        if let url = webURL(t) { NSWorkspace.shared.open(url); return url.host() ?? t }
        guard let app = findApp(t) else { return nil }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        return app.deletingPathExtension().lastPathComponent
    }

    static func webURL(_ t: String) -> URL? {
        if t.lowercased().hasPrefix("http"), let u = URL(string: t) { return u }
        guard !t.contains(" "), t.range(of: #"^[\w-]+(\.[\w-]+)+(/.*)?$"#, options: .regularExpression) != nil else { return nil }
        return URL(string: "https://" + t)
    }

    /// Finds an installed app by (fuzzy) name in the usual folders.
    static func findApp(_ name: String) -> URL? {
        let want = name.lowercased().replacingOccurrences(of: ".app", with: "")
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                    NSHomeDirectory().components(separatedBy: "/Library/Containers").first! + "/Applications"]
        let apps = dirs.flatMap { d in
            ((try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []).filter { $0.hasSuffix(".app") }
                .map { URL(fileURLWithPath: d).appendingPathComponent($0) }
        }
        func n(_ u: URL) -> String { u.deletingPathExtension().lastPathComponent.lowercased() }
        return apps.first { n($0) == want } ?? apps.first { n($0).hasPrefix(want) } ?? apps.first { n($0).contains(want) }
    }
}
