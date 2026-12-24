import Foundation
import Security

/// Fast replies from Groq's free tier for general chat. Never gets your planner, memories, files or messages:
/// `PrivacyRouter` decides in code, and anything personal or unclear stays on the local model.
struct CloudModel {
    /// Tried in order; Groq retires models now and then.
    static let models = ["openai/gpt-oss-120b", "qwen/qwen3.8-27b", "openai/gpt-oss-20b"]
    private static let account = "groq-api-key"

    static var key: String? {
        get {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Timetable Buddy",
                                    kSecAttrAccount as String: account, kSecReturnData as String: true]
            var out: AnyObject?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            let s = String(decoding: d, as: UTF8.self)
            return s.isEmpty ? nil : s
        }
        set {
            let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Timetable Buddy",
                                       kSecAttrAccount as String: account]
            SecItemDelete(base as CFDictionary)
            if let v = newValue?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
                var add = base; add[kSecValueData as String] = Data(v.utf8)
                SecItemAdd(add as CFDictionary, nil)
            }
        }
    }

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "cloudChatOn") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "cloudChatOn") }
    }
    static var ready: Bool { enabled && key != nil }

    /// Run all of Buddy's thinking on Groq (planner changes, memory, digests, Mac study), so no local model needs loading.
    static var everything: Bool {
        get { UserDefaults.standard.object(forKey: "cloudEverything") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "cloudEverything") }
    }
    static var runsEverything: Bool { everything && key != nil }

    /// A full conversation (system prompt included), for when Groq does all the work.
    static func chat(messages: [LocalModel.Message], temperature: Double, maxTokens: Int) async throws -> String {
        var last: Error = Failure(errorDescription: "No model")
        for m in models {
            guard let key else { throw Failure(errorDescription: "No Groq key") }
            var r = URLRequest(url: URL(string: "https://api.groq.com/openai/v1/chat/completions")!)
            r.httpMethod = "POST"; r.timeoutInterval = 40
            r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var body: [String: Any] = ["model": m, "temperature": temperature, "max_tokens": maxTokens + 400,
                                       "messages": messages.map { ["role": $0.role, "content": $0.content] }]
            // Reasoning models: keep the thinking short so replies stay fast (and don't eat the token budget).
            if m.contains("gpt-oss") { body["reasoning_effort"] = "low" }
            if m.contains("qwen") { body["reasoning_effort"] = "none" }
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, resp) = try await URLSession.shared.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            if code == 200, let text = ((json?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String {
                return LocalModel.stripThinking(text).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let msg = (json?["error"] as? [String: Any])?["message"] as? String ?? "HTTP \(code)"
            // Retired model or this model's free limit used up: try the next one.
            last = Failure(errorDescription: code == 429 ? "Groq's free limit is used up for now" : "Groq: \(msg)")
            if code == 404 || code == 429 || msg.contains("decommissioned") || msg.contains("does not exist") { continue }
            throw last
        }
        throw last
    }

    struct Failure: LocalizedError { let errorDescription: String?; var retired = false }

    static let system = """
    You are Buddy, a warm, quick personal assistant living on the user's Mac. Reply in 1–3 short sentences unless asked for more. \
    Plain text, no markdown headings. You can't see the user's schedule, files, messages or notes in this mode; if they ask about \
    those, say briefly that you don't have that here and suggest how they could ask (e.g. "what's on today?"). \
    Never say "ask me again". If a message is a short answer (a date, a name, yes/no), read it as answering \
    your previous question. Never claim you added, changed, opened or checked anything.
    """

    /// - Parameter history: earlier general-chat turns only (never private ones).
    static func chat(_ message: String, history: [(user: Bool, text: String)] = []) async throws -> String {
        var last: Error = Failure(errorDescription: "No model")
        for m in models {
            do { return try await chat(message, history: history, model: m) }
            catch let f as Failure where f.retired { last = f; continue }
        }
        throw last
    }

    private static func chat(_ message: String, history: [(user: Bool, text: String)], model: String) async throws -> String {
        guard let key else { throw Failure(errorDescription: "No Groq key") }
        let now = Date().formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute())
        var messages: [[String: String]] = [["role": "system", "content": system + "\nIt is now \(now) (the user's local time). Use this for any question about the time or date."]]
        for h in history.suffix(6) { messages.append(["role": h.user ? "user" : "assistant", "content": h.text]) }
        messages.append(["role": "user", "content": message])
        var r = URLRequest(url: URL(string: "https://api.groq.com/openai/v1/chat/completions")!)
        r.httpMethod = "POST"; r.timeoutInterval = 12
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["model": model, "messages": messages, "temperature": 0.6, "max_tokens": 700]
        if model.contains("gpt-oss") { body["reasoning_effort"] = "low" }
        if model.contains("qwen") { body["reasoning_effort"] = "none" }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard code == 200, let text = ((json?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String else {
            let msg = (json?["error"] as? [String: Any])?["message"] as? String ?? "HTTP \(code)"
            let retired = code == 404 || msg.contains("decommissioned") || msg.contains("does not exist")
            throw Failure(errorDescription: code == 429 ? "Groq's free limit is used up for now" : "Groq: \(msg)", retired: retired)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Decides, in code, whether a message is safe to send to the cloud. When in doubt it says no.
enum PrivacyRouter {
    /// Words that mean the message is about you, your stuff, or something only the Mac can do.
    static let privateWords: [String] = [
        // you and your things
        "my", "mine", "our", "myself", "i've", "i'm", "i am", "i have", "i need", "i want", "i should", "i'll",
        // planner and time
        "task", "todo", "to-do", "plan", "planner", "schedule", "timetable", "calendar", "event", "meeting", "remind", "reminder",
        "today", "tonight", "tomorrow", "yesterday", "week", "weekend", "monday", "tuesday", "wednesday", "thursday", "friday",
        "saturday", "sunday", "morning", "evening", "deadline", "due", "exam", "class", "lesson", "homework", "focus",
        "add", "remove", "delete", "tick", "done", "move", "cancel", "undo", "free time", "busy",
        // Mac, files, apps, people
        "file", "folder", "document", "pdf", "photo", "desktop", "downloads", "laptop", "mac", "computer", "open", "find",
        "send", "whatsapp", "message", "email", "mail", "chat with", "claude", "project", "shortcut", "volume", "play", "pause",
        "spotify", "music", "memory", "remember", "forget", "note", "journal", "password", "bank", "address", "phone",
        "battery", "screen time", "who is", "about me", "you know",
    ]

    static func isGeneral(_ message: String) -> Bool {
        let s = " " + message.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        let words = Set(s.split { !$0.isLetter && $0 != "'" && $0 != "-" }.map(String.init))
        for w in privateWords {
            if w.contains(" ") { if s.contains(w) { return false } } else if words.contains(w) { return false }
        }
        // Names of people (capitalised words mid-sentence) usually mean someone you know.
        let raw = message.split(separator: " ").dropFirst()
        if raw.contains(where: { $0.first?.isUppercase == true && $0.count > 1 && $0 != "I" && !$0.hasPrefix("I'") }) { return false }
        return message.count < 600
    }
}
