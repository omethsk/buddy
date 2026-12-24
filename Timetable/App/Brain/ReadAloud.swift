import AppKit
import PDFKit

/// "Dictate this for me": reads aloud whatever you were looking at when you pressed ⌘⇧A — the selected text,
/// or the whole PDF/document open in the front app — in Buddy's voice, with natural pauses at punctuation.
@MainActor
enum ReadAloud {
    /// Grabbed the moment ⌘⇧A is pressed, before Buddy's pop-up takes focus.
    struct Source { var selection: String?; var document: URL?; var app: String? }
    static var last: Source?
    static private(set) var reading = false

    /// Phrases that mean "read it to me".
    static func wants(_ q: String) -> Bool {
        let l = q.lowercased()
        return ["dictate this", "dictate it", "dictate that", "dictate the", "dictate my", "read this", "read it to me", "read it out",
                "read that", "read aloud", "read out", "read me", "read the pdf", "read this pdf", "say this", "speak this"]
            .contains { l.contains($0) }
    }

    static func wantsStop(_ q: String) -> Bool {
        let l = q.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return reading && ["stop", "stop reading", "shut up", "quiet", "pause", "enough", "stop dictating"].contains(l)
    }

    // MARK: Capture

    /// The last app you used other than Buddy, kept up to date so "this" still works after the pop-up opens.
    private static var lastApp: NSRunningApplication?
    private static var watching: NSObjectProtocol?
    static func startWatching() {
        guard watching == nil else { return }
        lastApp = NSWorkspace.shared.frontmostApplication.flatMap { $0.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : $0 }
        watching = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
            MainActor.assumeIsolated { lastApp = app }
        }
    }

    /// Reads straight from the last app (no keystrokes): its selection, else its open document.
    static func fromLastApp() async -> Source? {
        guard let app = lastApp, !app.isTerminated else { return nil }
        let el = AXUIElementCreateApplication(app.processIdentifier)
        var focused: CFTypeRef?, sel: CFTypeRef?
        var selection: String?
        if AXUIElementCopyAttributeValue(el, kAXFocusedUIElementAttribute as CFString, &focused) == .success, let f = focused,
           AXUIElementCopyAttributeValue(f as! AXUIElement, kAXSelectedTextAttribute as CFString, &sel) == .success,
           let t = (sel as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { selection = t }
        var doc = frontDocument(pid: app.processIdentifier)
        if doc == nil { doc = await scriptedDocument(app) }
        guard selection != nil || doc != nil else { return nil }
        return Source(selection: selection, document: doc, app: app.localizedName)
    }

    /// Apps that answer AppleScript's "path of front document" (Preview, TextEdit, Pages…).
    private static func scriptedDocument(_ app: NSRunningApplication) async -> URL? {
        guard let id = app.bundleIdentifier,
              ["com.apple.Preview", "com.apple.TextEdit", "com.apple.iWork.Pages", "com.apple.iWork.Keynote"].contains(id) else { return nil }
        let src = "tell application id \"\(id)\" to get path of front document"
        return await Task.detached { () -> URL? in
            var err: NSDictionary?
            guard let path = NSAppleScript(source: src)?.executeAndReturnError(&err).stringValue else { return nil }
            return URL(fileURLWithPath: path)
        }.value
    }

    /// Called on ⌘⇧A while the other app is still in front. Returns quickly; the ⌘C fallback is only used
    /// when Accessibility can't see the selection and no document is open.
    static func snapshot() async {
        let front = NSWorkspace.shared.frontmostApplication
        guard front?.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        var s = Source(selection: axSelection(), document: frontDocument(pid: front?.processIdentifier), app: front?.localizedName)
        if s.selection == nil, s.document == nil { s.selection = await QuickCapture.selectedText() }
        last = s
    }

    private static func axSelection() -> String? {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success, let el = focused else { return nil }
        var sel: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el as! AXUIElement, kAXSelectedTextAttribute as CFString, &sel) == .success,
              let t = (sel as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// The file open in the front window (Preview, TextEdit, Pages, Word…), via Accessibility's AXDocument.
    private static func frontDocument(pid: pid_t?) -> URL? {
        guard let pid else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var win: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &win) == .success, let w = win else { return nil }
        var doc: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w as! AXUIElement, kAXDocumentAttribute as CFString, &doc) == .success,
              let s = doc as? String, let u = URL(string: s), u.isFileURL else { return nil }
        return u
    }

    // MARK: Text

    /// What to read, and a short label for the chat.
    static func text(from s: Source) -> (String, String)? {
        if let sel = s.selection, sel.count > 1 { return (clean(sel), "your selection") }
        guard let u = s.document else { return nil }
        if u.pathExtension.lowercased() == "pdf", let pdf = PDFDocument(url: u) {
            var pages: [String] = []
            for i in 0..<pdf.pageCount { if let t = pdf.page(at: i)?.string { pages.append(stripPageFurniture(t)) } }
            let all = clean(pages.joined(separator: "\n\n"))
            return all.isEmpty ? nil : (all, u.lastPathComponent)
        }
        if let a = try? NSAttributedString(url: u, options: [:], documentAttributes: nil), !a.string.isEmpty {
            return (clean(a.string), u.lastPathComponent)
        }
        return nil
    }

    /// Drops lone page numbers and very short repeated header/footer lines.
    private static func stripPageFurniture(_ page: String) -> String {
        page.components(separatedBy: .newlines).filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { return true }
            if t.range(of: #"^(page\s*)?\d{1,4}(\s*(of|/)\s*\d{1,4})?$"#, options: [.regularExpression, .caseInsensitive]) != nil { return false }
            return true
        }.joined(separator: "\n")
    }

    /// Makes PDF text read like prose: rejoins words split across lines, merges wrapped lines into sentences,
    /// keeps paragraph breaks, and spells out symbols that would otherwise be skipped or read oddly.
    static func clean(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "\r", with: "\n")
        s = s.replacingOccurrences(of: #"(\w)-\n(\w)"#, with: "$1$2", options: .regularExpression)       // hyphen-\nated
        s = s.replacingOccurrences(of: #"\n{2,}"#, with: "\u{2029}", options: .regularExpression)        // keep paragraphs
        s = s.replacingOccurrences(of: #"\s*\n\s*"#, with: " ", options: .regularExpression)             // unwrap lines
        s = s.replacingOccurrences(of: "\u{2029}", with: "\n\n")
        s = s.replacingOccurrences(of: #"[•▪●◦■]\s*"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: " & ", with: " and ")
        s = s.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Speaking

    static func start(_ text: String) {
        reading = true
        Task {
            _ = await NeuralVoice.shared.speakLong(text)
            reading = false
        }
    }

    static func stop() {
        NeuralVoice.shared.stop()
        reading = false
    }
}
