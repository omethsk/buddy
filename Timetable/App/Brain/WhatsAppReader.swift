import AppKit

/// Reads messages from WhatsApp Desktop through Accessibility. Read-only: it may switch which chat is shown,
/// but never touches the message box or any send button.
@MainActor
enum WhatsAppReader {
    struct Message: Equatable {
        var fromMe: Bool
        var text: String
        /// "5 November", or "" when WhatsApp didn't say.
        var day: String
        var time: String
    }

    /// What Buddy should read: whose chat and, optionally, which day.
    struct Wanted: Equatable {
        var contact: String
        var day: Date?
    }

    /// Puts the chat after this line in a Claude request, so project routing learns only from what was asked.
    static let marker = "\n\n--- WhatsApp messages"

    /// "check Sam's WhatsApp messages from yesterday", "read my whatsapp chat with Jordan".
    static func wanted(in text: String, now: Date) -> Wanted? {
        guard text.range(of: "whatsapp", options: .caseInsensitive) != nil else { return nil }
        let patterns = [#"(\p{L}[\p{L}\-]*)['’]s\s+(whatsapp|messages|texts|chat)"#,
                        #"whatsapp\s+(?:messages?|texts?|chat)?\s*(?:from|of|with|by)\s+(\p{L}[\p{L}\-]*)"#,
                        #"(?:messages?|texts?|chat)\s+(?:from|with)\s+(\p{L}[\p{L}\-]*)"#]
        let ns = text as NSString
        for p in patterns {
            guard let m = try? NSRegularExpression(pattern: p, options: .caseInsensitive).firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { continue }
            let name = ns.substring(with: m.range(at: 1))
            guard !["my", "his", "her", "their", "the"].contains(name.lowercased()) else { continue }
            let lower = text.lowercased(), cal = TimeZoneConfig.calendar
            let day: Date? = lower.contains("yesterday") ? cal.date(byAdding: .day, value: -1, to: now)
                : lower.contains("today") ? now : nil
            return Wanted(contact: name, day: day)
        }
        return nil
    }

    enum Failure: LocalizedError {
        case notRunning, noAccess, chatNotFound(String), empty(String)
        var errorDescription: String? {
            switch self {
            case .notRunning: "WhatsApp isn't open. Open WhatsApp Desktop and ask again."
            case .noAccess: "Buddy needs Accessibility access to read WhatsApp (System Settings → Privacy & Security → Accessibility)."
            case .chatNotFound(let n): "I couldn't find a chat with \(n) in WhatsApp's chat list. Open their chat in WhatsApp and ask again."
            case .empty(let n): "I opened \(n)'s chat but couldn't see any messages for that day. Scroll to them in WhatsApp and ask again."
            }
        }
    }

    /// Opens the contact's chat (if it isn't already open) and returns the messages on screen.
    static func read(_ wanted: Wanted) async throws -> (contact: String, messages: [Message]) {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "net.whatsapp.WhatsApp").first else { throw Failure.notRunning }
        guard AXIsProcessTrusted() else { throw Failure.noAccess }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        // WhatsApp only builds its accessibility tree once something asks for it.
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var windows = attr(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
        // Running with its window closed: reopening the app brings the window back.
        if windows.isEmpty, let url = app.bundleURL {
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
        for _ in 0..<10 where windows.isEmpty {
            try? await Task.sleep(for: .milliseconds(300))
            windows = attr(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
        }
        guard let window = windows.first else { throw Failure.notRunning }

        var contact = openChatName(in: window)
        if contact.map({ !matches($0, wanted.contact) }) ?? true {
            // Chat list rows are labelled "Name | last message…"; press the one whose name matches.
            let rows = all(in: window) { e in
                guard let label = attr(e, kAXDescriptionAttribute) as? String ?? attr(e, kAXValueAttribute) as? String,
                      ["AXButton", "AXStaticText"].contains(attr(e, kAXRoleAttribute) as? String ?? "") else { return false }
                return attr(e, kAXIdentifierAttribute) as? String != "NavigationBar_HeaderViewButton"
                    && (label.components(separatedBy: "|").count > 1 || !label.contains("message,")) && matches(clean(label), wanted.contact)
            }
            guard let row = rows.first(where: { attr($0, kAXRoleAttribute) as? String == "AXButton" }) ?? rows.first else {
                throw Failure.chatNotFound(wanted.contact)
            }
            AXUIElementPerformAction(row, kAXPressAction as CFString)
            try? await Task.sleep(for: .milliseconds(900))
            contact = openChatName(in: window)
            guard let c = contact, matches(c, wanted.contact) else { throw Failure.chatNotFound(wanted.contact) }
        }

        let bubbles = all(in: window) { attr($0, kAXIdentifierAttribute) as? String == "WAMessageBubbleTableViewCell" }
        var messages = bubbles.compactMap { e in (attr(e, kAXDescriptionAttribute) as? String ?? attr(e, kAXValueAttribute) as? String).flatMap(parse) }
        if let day = wanted.day {
            let label = day.formatted(Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).day().month(.wide))
            messages = messages.filter { $0.day == label || ($0.day == "Yesterday" && TimeZoneConfig.calendar.isDateInYesterday(day)) }
        }
        let name = contact ?? wanted.contact
        guard !messages.isEmpty else { throw Failure.empty(name) }
        return (name, messages)
    }

    /// One bubble's label: "Replying to X.\nmessage, Call me, 5 November at 19:47, Received…" or "Your message, …".
    static func parse(_ raw: String) -> Message? {
        let s = clean(raw).components(separatedBy: "\n").last ?? ""
        let fromMe = s.hasPrefix("Your message")
        guard fromMe || s.hasPrefix("message,") else { return nil }  // Calls, stickers, photos, deleted messages.
        var body = String(s.drop(while: { $0 != "," }).dropFirst()).trimmingCharacters(in: .whitespaces)
        var day = "", time = ""
        let stamp = #",\s*((\d{1,2} \p{L}+|Yesterday|Today)(?: \d{4})? at (\d{1,2}[:.]\d{2}))"#
        if let r = body.range(of: stamp, options: .regularExpression, range: body.startIndex..<body.endIndex) {
            let found = String(body[r]).trimmingCharacters(in: CharacterSet(charactersIn: ", "))
            let parts = found.components(separatedBy: " at ")
            day = parts.first ?? ""; time = parts.count > 1 ? parts[1] : ""
            body = String(body[..<r.lowerBound])
        }
        body = body.trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty, body != "This message was deleted." else { return nil }
        return Message(fromMe: fromMe, text: body, day: day, time: time)
    }

    /// The chat as text for a prompt.
    static func transcript(contact: String, _ messages: [Message]) -> String {
        messages.map { "- \($0.fromMe ? "Me" : contact)\($0.time.isEmpty ? "" : " (\($0.day) \($0.time))"): \($0.text)" }.joined(separator: "\n")
    }

    private static func openChatName(in window: AXUIElement) -> String? {
        all(in: window) { attr($0, kAXIdentifierAttribute) as? String == "NavigationBar_HeaderViewButton" }.first
            .flatMap { attr($0, kAXDescriptionAttribute) as? String ?? attr($0, kAXTitleAttribute) as? String }.map(clean)
    }

    private static func matches(_ label: String, _ name: String) -> Bool {
        let first = label.components(separatedBy: "|")[0]
        return first.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: name), options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// WhatsApp pads labels with invisible direction marks.
    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "[\u{200E}\u{200F}\u{202A}-\u{202E}]", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    private static func attr(_ e: AXUIElement, _ a: String) -> CFTypeRef? {
        var v: CFTypeRef?
        AXUIElementCopyAttributeValue(e, a as CFString, &v)
        return v
    }

    private static func all(in e: AXUIElement, depth: Int = 0, where test: (AXUIElement) -> Bool) -> [AXUIElement] {
        guard depth < 40 else { return [] }
        var out = test(e) ? [e] : []
        for c in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { out += all(in: c, depth: depth + 1, where: test) }
        return out
    }
}
