import AppKit
import WebKit

/// "Download the pictures sent today in the Instagram chat 'stupid mf'".
/// Uses Buddy's own Instagram sign-in (a private web view you log into once yourself), finds the chat
/// in your inbox, and saves the photos and videos from that day to ~/Downloads/Instagram/<chat>/.
@MainActor
enum InstagramSaver {
    struct Wanted { var chat: String; var day: Date; var videos: Bool }

    enum Failure: LocalizedError {
        case signIn, chatNotFound(String), nothing(String), blocked(String)
        var errorDescription: String? {
            switch self {
            case .signIn: "I need you to sign in to Instagram once. I've opened a Buddy window for it; sign in there and ask me again."
            case .chatNotFound(let c): "I couldn't find an Instagram chat called \"\(c)\" in your recent chats."
            case .nothing(let c): "There were no photos in \"\(c)\" for that day."
            case .blocked(let why): "Instagram didn't let me read the chat (\(why)). Try again in a minute."
            }
        }
    }

    // MARK: Understanding the request

    static func wanted(in text: String, now: Date) -> Wanted? {
        let lower = text.lowercased()
        guard lower.contains("instagram") || lower.contains(" insta") || lower.contains(" ig ") else { return nil }
        guard lower.range(of: #"\b(download|save|get|grab|pull)\b"#, options: .regularExpression) != nil,
              lower.range(of: #"\b(pics?|pictures?|photos?|images?|media|videos?)\b"#, options: .regularExpression) != nil else { return nil }
        let patterns = [#"["“'‘](.+?)["”'’]"#,
                        #"(?:chat|group|dm|gc|conversation)\s+(?:saying|says|called|named|titled)\s+(.+?)(?=\s+(?:today|yesterday|from|on|in)\b|[.?!]*$)"#,
                        #"(?:from|in)\s+(?:the\s+)?(?:instagram\s+|insta\s+|ig\s+)?(?:chat|group|dm|gc)\s+(?:with\s+)?(.+?)(?=\s+(?:today|yesterday|on|in)\b|[.?!]*$)"#,
                        #"(?:from|by)\s+(?!the\b|my\b|instagram\b)([\p{L}\d._]+)"#]
        let ns = text as NSString
        var chat: String?
        for p in patterns {
            if let m = try? NSRegularExpression(pattern: p, options: .caseInsensitive).firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                let c = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
                if !c.isEmpty, !["instagram", "insta", "today", "yesterday"].contains(c.lowercased()) { chat = c; break }
            }
        }
        guard let chat else { return nil }
        let cal = TimeZoneConfig.calendar
        let day = lower.contains("yesterday") ? cal.date(byAdding: .day, value: -1, to: now)! : now
        return Wanted(chat: chat, day: day, videos: lower.range(of: #"\b(videos?|media)\b"#, options: .regularExpression) != nil)
    }

    // MARK: Doing it

    /// Saves the matching photos and returns the folder and how many were saved.
    static func download(_ w: Wanted, progress: (String) -> Void) async throws -> (folder: URL, count: Int, chat: String) {
        let web = try await session()
        progress("Finding \"\(w.chat)\" on Instagram…")
        guard let thread = try await findThread(w.chat, web) else { throw Failure.chatNotFound(w.chat) }
        progress("Looking through \(thread.title)…")
        let cal = TimeZoneConfig.calendar
        let start = cal.startOfDay(for: w.day), end = cal.date(byAdding: .day, value: 1, to: start)!
        var urls: [(URL, Date, String)] = []
        var cursor: String?
        pages: for _ in 0..<15 {
            let path = "/api/v1/direct_v2/threads/\(thread.id)/?limit=40" + (cursor.map { "&cursor=\($0)" } ?? "")
            let json = try await api(path, web)
            guard let t = json["thread"] as? [String: Any], let items = t["items"] as? [[String: Any]] else { break }
            for item in items {
                let when = Date(timeIntervalSince1970: (Double("\(item["timestamp"] ?? 0)") ?? 0) / 1_000_000)
                if when < start { break pages }
                guard when < end else { continue }
                for (u, ext) in media(in: item, videos: w.videos) { urls.append((u, when, ext)) }
            }
            guard (t["has_older"] as? Bool) == true, let c = t["oldest_cursor"] as? String else { break }
            cursor = c
        }
        guard !urls.isEmpty else { throw Failure.nothing(thread.title) }

        let safe = thread.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads/Instagram/\(safe)/\(start.formatted(.iso8601.year().month().day()))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).hour(.twoDigits(amPM: .omitted)).minute().second()
        var saved = 0
        for (i, (u, when, ext)) in urls.reversed().enumerated() {
            progress("Saving \(i + 1) of \(urls.count)…")
            guard let (tmp, resp) = try? await URLSession.shared.download(from: u),
                  (resp as? HTTPURLResponse)?.statusCode == 200 else { continue }
            let name = "\(when.formatted(stamp).replacingOccurrences(of: ":", with: "."))-\(i + 1).\(ext)"
            let dest = folder.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: dest)
            if (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil { saved += 1 }
        }
        return (folder, saved, thread.title)
    }

    /// Photos (and videos if asked) sent in a message, including albums. Skips view-once media.
    private static func media(in item: [String: Any], videos: Bool) -> [(URL, String)] {
        func best(_ m: [String: Any]) -> (URL, String)? {
            if videos, let v = (m["video_versions"] as? [[String: Any]])?.first, let s = v["url"] as? String, let u = URL(string: s) { return (u, "mp4") }
            if let c = ((m["image_versions2"] as? [String: Any])?["candidates"] as? [[String: Any]])?.first,
               let s = c["url"] as? String, let u = URL(string: s) { return (u, "jpg") }
            return nil
        }
        switch item["item_type"] as? String {
        case "media":
            guard let m = item["media"] as? [String: Any] else { return [] }
            if let album = m["carousel_media"] as? [[String: Any]] { return album.compactMap(best) }
            return best(m).map { [$0] } ?? []
        case "media_share":
            guard let m = item["media_share"] as? [String: Any] else { return [] }
            if let album = m["carousel_media"] as? [[String: Any]] { return album.compactMap(best) }
            return best(m).map { [$0] } ?? []
        default: return []
        }
    }

    private static func findThread(_ name: String, _ web: WKWebView) async throws -> (id: String, title: String)? {
        let want = name.lowercased().filter { $0.isLetter || $0.isNumber }
        var cursor: String?
        var fuzzy: (id: String, title: String)?
        for _ in 0..<6 {
            let json = try await api("/api/v1/direct_v2/inbox/?persistentBadging=true&limit=40" + (cursor.map { "&cursor=\($0)" } ?? ""), web)
            guard let inbox = json["inbox"] as? [String: Any], let threads = inbox["threads"] as? [[String: Any]] else { break }
            for t in threads {
                guard let id = t["thread_id"] as? String else { continue }
                let users = (t["users"] as? [[String: Any]]) ?? []
                let names = [t["thread_title"] as? String] + users.flatMap { [$0["username"] as? String, $0["full_name"] as? String] }
                let title = (t["thread_title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (users.first?["username"] as? String) ?? name
                for n in names.compactMap({ $0 }) {
                    let k = n.lowercased().filter { $0.isLetter || $0.isNumber }
                    if k == want { return (id, title) }
                    if fuzzy == nil, !k.isEmpty, k.contains(want) || want.contains(k) { fuzzy = (id, title) }
                }
            }
            guard (inbox["has_older"] as? Bool) == true, let c = inbox["oldest_cursor"] as? String else { break }
            cursor = c
        }
        return fuzzy
    }

    // MARK: The Instagram session

    private static var webView: WKWebView?
    private static var signInWindow: NSWindow?

    /// A web view on instagram.com that's signed in, or throws `.signIn` after showing the sign-in window.
    private static func session() async throws -> WKWebView {
        let web: WKWebView
        if let w = webView { web = w } else {
            let cfg = WKWebViewConfiguration()
            cfg.websiteDataStore = .default()   // keeps the sign-in between launches
            web = WKWebView(frame: NSRect(x: 0, y: 0, width: 420, height: 720), configuration: cfg)
            web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
            webView = web
        }
        if web.url?.host?.hasSuffix("instagram.com") != true {
            web.load(URLRequest(url: URL(string: "https://www.instagram.com/")!))
            for _ in 0..<40 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(250)) }
        }
        let cookies = await web.configuration.websiteDataStore.httpCookieStore.allCookies()
        guard cookies.contains(where: { $0.name == "sessionid" && $0.domain.contains("instagram.com") }) else {
            showSignIn(web)
            throw Failure.signIn
        }
        return web
    }

    private static func showSignIn(_ web: WKWebView) {
        if signInWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 720), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            w.title = "Sign in to Instagram for Buddy"
            w.isReleasedWhenClosed = false
            signInWindow = w
        }
        signInWindow?.contentView = web
        web.load(URLRequest(url: URL(string: "https://www.instagram.com/accounts/login/")!))
        signInWindow?.center()
        signInWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Calls Instagram's web API from inside the signed-in page, the same way instagram.com does.
    private static func api(_ path: String, _ web: WKWebView) async throws -> [String: Any] {
        let js = """
        const r = await fetch(path, { credentials: 'include', headers: { 'X-IG-App-ID': '936619743392459', 'X-Requested-With': 'XMLHttpRequest' } });
        return JSON.stringify({ status: r.status, body: await r.text() });
        """
        let out = try await web.callAsyncJavaScript(js, arguments: ["path": path], contentWorld: .page) as? String ?? ""
        guard let wrap = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any] else { throw Failure.blocked("no reply") }
        let status = wrap["status"] as? Int ?? 0
        if status == 401 || status == 403 { showSignIn(web); throw Failure.signIn }
        guard status == 200, let body = wrap["body"] as? String,
              let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else { throw Failure.blocked("error \(status)") }
        return json
    }
}
