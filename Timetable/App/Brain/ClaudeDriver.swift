import AppKit
import ApplicationServices

/// Operates the Claude desktop app the way you would: switch to the Claude tab, open a project (or a new chat),
/// pick the model, paste the request and send it. Every step finds its control by name through Accessibility,
/// checks Claude is the front app before acting, and stops with a clear message if anything doesn't match.
@MainActor
enum ClaudeDriver {
    static let bundleID = "com.anthropic.claudefordesktop"

    struct Failure: LocalizedError {
        let step: String
        var errorDescription: String? { step }
    }

    struct Request {
        var prompt: String
        /// Project name as shown in Claude's sidebar, or nil for a new chat.
        var project: String?
        /// e.g. "Opus 5.5"; nil keeps whatever is selected.
        var model: String?
        /// "Low", "Medium" or "High"; nil keeps the current setting.
        var effort: String?
    }

    /// Asks macOS for Accessibility (shows the system prompt the first time).
    static func ensureTrusted(prompt: Bool = true) -> Bool {
        let opts = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    /// Runs the whole flow. Returns a short summary of what was done.
    static func run(_ r: Request) async throws -> String {
        guard ensureTrusted() else {
            throw Failure(step: "Buddy needs Accessibility permission to use the Claude app. Turn it on in System Settings → Privacy & Security → Accessibility, then ask again.")
        }
        let app = try await bringClaudeForward()
        let root = AXUIElementCreateApplication(app.processIdentifier)
        // Electron apps only expose their full interface once asked to.
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        try await Task.sleep(for: .milliseconds(600))

        // 1. The Claude (chat) tab, not Code.
        guard let chatTab = await waitFor(root, timeout: 5, { role($0) == "AXRadioButton" && label($0) == "Claude" }) else {
            throw Failure(step: "Couldn't find the Claude tab in the Claude app.")
        }
        if !isSelected(chatTab) {
            try await press(chatTab, app: app)
            guard await waitUntil(timeout: 5, { isSelected(chatTab) }) else { throw Failure(step: "Couldn't switch the Claude app to its Claude tab.") }
            try await Task.sleep(for: .milliseconds(800))
        }

        // 2. The project, or a fresh chat.
        var place = "a new chat"
        if let project = r.project {
            guard let item = await waitFor(root, timeout: 5, { isClickable($0) && label($0).caseInsensitiveCompare(project) == .orderedSame }) else {
                throw Failure(step: "Couldn't find the “\(project)” project in Claude's sidebar. Make sure it's pinned or visible there.")
            }
            try await press(item, app: app)
            place = "the \(project) project"
        } else {
            guard let new = await waitFor(root, timeout: 5, { isClickable($0) && ["New chat", "New"].contains(label($0)) }) else {
                throw Failure(step: "Couldn't find Claude's New chat button.")
            }
            try await press(new, app: app)
        }
        try await Task.sleep(for: .milliseconds(1200))

        // 3. Model and effort (both live in the model menu).
        var modelNote = ""
        if r.model != nil || r.effort != nil {
            modelNote = try await chooseModel(root: root, app: app, model: r.model, effort: r.effort)
        }

        // 4. The message box: focus it, paste the request, send.
        guard let box = await waitFor(root, timeout: 6, { isEditable($0) }) else {
            throw Failure(step: "Couldn't find the message box in \(place).")
        }
        try ensureFront(app)
        AXUIElementSetAttributeValue(box, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        try await Task.sleep(for: .milliseconds(250))
        try await paste(r.prompt, app: app)
        try await Task.sleep(for: .milliseconds(400))
        try ensureFront(app)
        key(36) // Return
        return "Sent to Claude in \(place)" + modelNote
    }

    /// The text of Claude's most recent answer in the Claude app (no clicking; works even if Claude is behind other windows).
    static func readLatestReply() -> String? {
        guard ensureTrusted(prompt: true),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var queue: [AXUIElement] = (attr(root, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        var latest: String?
        var seen = 0
        while !queue.isEmpty, seen < 30000 {
            let e = queue.removeFirst()
            seen += 1
            let text = label(e)
            // Messages come in order, so the last one found is the newest.
            if text.hasPrefix("Claude responded:") { latest = text }
            if let kids = attr(e, kAXChildrenAttribute) as? [AXUIElement] { queue.append(contentsOf: kids) }
        }
        guard let l = latest else { return nil }
        let body = l.dropFirst("Claude responded:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? nil : body
    }

    // MARK: Steps

    private static func bringClaudeForward() async throws -> NSRunningApplication {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        if running == nil {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                throw Failure(step: "The Claude app isn't installed.")
            }
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
        guard let app = await waitValue(timeout: 15, { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first }) else {
            throw Failure(step: "Claude didn't start.")
        }
        app.unhide()
        app.activate(options: [.activateAllWindows])
        guard await waitUntil(timeout: 5, { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID }) else {
            throw Failure(step: "Couldn't bring Claude to the front.")
        }
        // Its window must be on this desktop: a window on another Space isn't in the list.
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard await waitUntil(timeout: 5, { focusedWindow(root) != nil }) else {
            throw Failure(step: "Claude's window isn't on this desktop. Open Claude here and try again.")
        }
        return app
    }

    private static func chooseModel(root: AXUIElement, app: NSRunningApplication, model: String?, effort: String?) async throws -> String {
        guard let picker = find(root, { role($0) == "AXPopUpButton" && label($0).hasPrefix("Model") }) else {
            return " (couldn't find the model picker, so the model wasn't changed)"
        }
        let current = label(picker)
        let needModel = model.map { !current.localizedCaseInsensitiveContains($0) } ?? false
        let needEffort = effort.map { !current.localizedCaseInsensitiveContains($0) } ?? false
        if !needModel && !needEffort { return " with \(current.replacingOccurrences(of: "Model: ", with: ""))" }

        var done: [String] = []
        if needModel, let model {
            try await press(picker, app: app)
            if let item = await waitFor(root, timeout: 3, { isClickable($0) && label($0).localizedCaseInsensitiveContains(model) && $0 != picker }) {
                try await press(item, app: app)
                done.append(model)
            } else {
                key(53) // Esc closes the menu
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        if needEffort, let effort, let p = find(root, { role($0) == "AXPopUpButton" && label($0).hasPrefix("Model") }),
           !label(p).localizedCaseInsensitiveContains(effort) {
            try await press(p, app: app)
            if let item = await waitFor(root, timeout: 3, { isClickable($0) && label($0).caseInsensitiveCompare(effort) == .orderedSame }) {
                try await press(item, app: app)
                done.append("\(effort) effort")
            } else {
                key(53)
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        let now = find(root, { role($0) == "AXPopUpButton" && label($0).hasPrefix("Model") }).map(label)?.replacingOccurrences(of: "Model: ", with: "") ?? ""
        return done.isEmpty ? " (couldn't change the model; it's on \(now))" : " with \(now.isEmpty ? done.joined(separator: ", ") : now)"
    }

    /// Pastes through the clipboard (reliable for long text), then puts the old clipboard back.
    private static func paste(_ text: String, app: NSRunningApplication) async throws {
        let pb = NSPasteboard.general
        let saved = pb.pasteboardItems?.compactMap { item -> NSPasteboardItem? in
            let copy = NSPasteboardItem()
            for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        } ?? []
        pb.clearContents()
        pb.setString(text, forType: .string)
        try ensureFront(app)
        key(9, flags: .maskCommand) // ⌘V
        try await Task.sleep(for: .milliseconds(500))
        pb.clearContents()
        if !saved.isEmpty { pb.writeObjects(saved) }
    }

    // MARK: Acting safely

    private static func ensureFront(_ app: NSRunningApplication) throws {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
            throw Failure(step: "Stopped: another app came to the front while I was working in Claude, so I didn't click or type anything more.")
        }
    }

    /// AXPress first; if the control ignores it, a real click on its centre, only when that point is inside Claude's own window.
    private static func press(_ e: AXUIElement, app: NSRunningApplication) async throws {
        try ensureFront(app)
        if AXUIElementPerformAction(e, kAXPressAction as CFString) == .success { return }
        guard let frame = frame(e), let win = focusedWindow(AXUIElementCreateApplication(app.processIdentifier)),
              let wf = self.frame(win), wf.contains(CGPoint(x: frame.midX, y: frame.midY)) else {
            throw Failure(step: "Stopped: a control in Claude wasn't where expected, so I didn't click.")
        }
        let c = CGPoint(x: frame.midX, y: frame.midY)
        for t in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: c, mouseButton: .left)?.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private static func key(_ code: CGKeyCode, flags: CGEventFlags = []) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
    }

    // MARK: Accessibility helpers

    static func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    static func role(_ e: AXUIElement) -> String { attr(e, kAXRoleAttribute) as? String ?? "" }
    static func label(_ e: AXUIElement) -> String {
        for a in [kAXTitleAttribute, kAXDescriptionAttribute] { if let s = attr(e, a) as? String, !s.isEmpty { return s } }
        return ""
    }
    static func isClickable(_ e: AXUIElement) -> Bool {
        ["AXButton", "AXLink", "AXRadioButton", "AXMenuItem", "AXPopUpButton", "AXRow", "AXCell"].contains(role(e))
    }
    static func isEditable(_ e: AXUIElement) -> Bool {
        let r = role(e)
        guard r == "AXTextArea" || r == "AXTextField" else { return false }
        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &settable)
        return settable.boolValue && frame(e).map { $0.width > 200 } ?? false
    }
    static func isSelected(_ e: AXUIElement) -> Bool {
        (attr(e, kAXValueAttribute) as? NSNumber)?.intValue == 1 || (attr(e, kAXSelectedAttribute) as? Bool) == true
    }
    static func focusedWindow(_ root: AXUIElement) -> AXUIElement? {
        guard let w = attr(root, kAXFocusedWindowAttribute) else { return nil }
        return (w as! AXUIElement)
    }
    static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute) else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        AXValueGetValue(s as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    /// Breadth-first search of the app's windows (and open menus) for the first element matching `match`.
    static func find(_ root: AXUIElement, _ match: (AXUIElement) -> Bool) -> AXUIElement? {
        var queue: [AXUIElement] = (attr(root, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        var seen = 0
        while !queue.isEmpty, seen < 12000 {
            let e = queue.removeFirst()
            seen += 1
            if match(e) { return e }
            if let kids = attr(e, kAXChildrenAttribute) as? [AXUIElement] { queue.append(contentsOf: kids) }
        }
        return nil
    }

    private static func waitFor(_ root: AXUIElement, timeout: Double, _ match: @escaping (AXUIElement) -> Bool) async -> AXUIElement? {
        await waitValue(timeout: timeout) { find(root, match) }
    }

    private static func waitUntil(timeout: Double, _ ok: () -> Bool) async -> Bool {
        await waitValue(timeout: timeout) { ok() ? true : nil } ?? false
    }

    private static func waitValue<T>(timeout: Double, _ get: () -> T?) async -> T? {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if let v = get() { return v }
            try? await Task.sleep(for: .milliseconds(250))
        } while Date() < end
        return nil
    }
}
