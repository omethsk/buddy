import Foundation
import SQLite3

/// What came in on WhatsApp, Instagram and Telegram while you were away, read from macOS's own
/// Notification Center history (needs Full Disk Access). Covers the desktop apps and web notifications from the
/// browser (Gmail, Instagram, WhatsApp Web), and Gmail in Apple Mail.
enum MessageDigest {
    struct Item: Sendable { let app: String; let title: String; let body: String; let date: Date }

    struct Summary: Sendable {
        var byApp: [(app: String, items: [Item])] = []
        var isEmpty: Bool { byApp.isEmpty }
        var total: Int { byApp.reduce(0) { $0 + $1.items.count } }

        /// "3 WhatsApp messages (Sam, Mom), 2 emails in Gmail and 1 Instagram notification".
        var spoken: String {
            let parts = byApp.map { a, items -> String in
                let n = items.count
                let noun: String
                switch a {
                case "Gmail": noun = n == 1 ? "email in Gmail" : "emails in Gmail"
                case "Instagram": noun = n == 1 ? "Instagram notification" : "Instagram notifications"
                default: noun = "\(a) message" + (n == 1 ? "" : "s")
                }
                let who = MessageDigest.senders(items).prefix(3)
                let from = who.isEmpty ? "" : " from " + MessageDigest.list(Array(who)) + (MessageDigest.senders(items).count > 3 ? " and others" : "")
                return "\(n) \(noun)\(from)"
            }
            return "You have " + MessageDigest.list(parts) + "."
        }
    }

    /// Apps we report, by bundle id. Browsers are matched by the site in the notification instead.
    private static let apps: [String: String] = [
        "net.whatsapp.WhatsApp": "WhatsApp", "desktop.WhatsApp": "WhatsApp",
        "ru.keepcoder.Telegram": "Telegram", "org.telegram.desktop": "Telegram", "com.tdesktop.Telegram": "Telegram",
        "com.burbn.instagram": "Instagram",
    ]
    private static let browsers = ["company.thebrowser", "com.google.chrome", "com.apple.safari", "com.brave", "com.microsoft.edgemac",
                                   "org.mozilla.firefox", "com.vivaldi", "com.operasoftware"]

    static func senders(_ items: [Item]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for i in items {
            let t = i.title.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, t.count < 40, !seen.contains(t.lowercased()) else { continue }
            seen.insert(t.lowercased()); out.append(t)
        }
        return out
    }

    static func list(_ xs: [String]) -> String {
        switch xs.count {
        case 0: return ""
        case 1: return xs[0]
        default: return xs.dropLast().joined(separator: ", ") + " and " + xs.last!
        }
    }

    // MARK: Reading Notification Center

    private static var dbFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2")
    }

    static var canRead: Bool { FileManager.default.isReadableFile(atPath: dbFolder.appendingPathComponent("db").path) }

    /// Notifications from the four apps delivered after `since`, newest first, grouped by app.
    static func since(_ since: Date) -> Summary {
        var items: [Item] = []
        for (bundle, data, delivered) in records(after: since) {
            guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
            let req = plist["req"] as? [String: Any] ?? [:]
            let title = (req["titl"] as? String) ?? ""
            let sub = (req["subt"] as? String) ?? ""
            let body = (req["body"] as? String) ?? ""
            guard let app = appName(bundle: bundle, title: title, subtitle: sub, body: body) else { continue }
            // Web notifications usually put the site in the subtitle; the sender is the title.
            items.append(Item(app: app, title: cleanTitle(title, app: app), body: body, date: delivered))
        }
        let order = ["WhatsApp", "Instagram", "Telegram"]
        let grouped = Dictionary(grouping: items, by: \.app)
        return Summary(byApp: order.compactMap { a in grouped[a].map { (a, $0.sorted { $0.date > $1.date }) } })
    }

    private static func appName(bundle: String, title: String, subtitle: String, body: String) -> String? {
        let b = bundle.lowercased()
        if let a = apps.first(where: { $0.key.lowercased() == b })?.value { return a }
        let text = (title + " " + subtitle).lowercased()
        if browsers.contains(where: { b.hasPrefix($0) }) || b.contains("web") {
            if text.contains("mail.google") || text.contains("gmail") { return nil }  // no email in the digest
            if text.contains("instagram") { return "Instagram" }
            if text.contains("whatsapp") { return "WhatsApp" }
            if text.contains("telegram") { return "Telegram" }
        }
        return nil
    }

    private static func cleanTitle(_ t: String, app: String) -> String {
        var t = t
        for junk in [" - Gmail", " | Gmail", "Gmail", "WhatsApp", "Instagram", "Telegram", "mail.google.com", "web.whatsapp.com", "instagram.com"] {
            t = t.replacingOccurrences(of: junk, with: "", options: .caseInsensitive)
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    /// (bundle id, notification plist, delivered date) from a private copy of the database, so Notification Center is never locked.
    private static func records(after since: Date) -> [(String, Data, Date)] {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("buddy-notes-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        guard (try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)) != nil else { return [] }
        for f in ["db", "db-wal", "db-shm"] {
            let src = dbFolder.appendingPathComponent(f)
            if fm.fileExists(atPath: src.path) { try? fm.copyItem(at: src, to: tmp.appendingPathComponent(f)) }
        }
        var db: OpaquePointer?
        guard sqlite3_open_v2(tmp.appendingPathComponent("db").path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_close(db) }
        let sql = "SELECT app.identifier, record.data, record.delivered_date FROM record JOIN app ON app.app_id = record.app_id WHERE record.delivered_date > ? ORDER BY record.delivered_date DESC LIMIT 400"
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_double(st, 1, since.timeIntervalSinceReferenceDate)
        var out: [(String, Data, Date)] = []
        while sqlite3_step(st) == SQLITE_ROW {
            guard let c = sqlite3_column_text(st, 0), let blob = sqlite3_column_blob(st, 1) else { continue }
            let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(st, 1)))
            out.append((String(cString: c), data, Date(timeIntervalSinceReferenceDate: sqlite3_column_double(st, 2))))
        }
        return out
    }
}
