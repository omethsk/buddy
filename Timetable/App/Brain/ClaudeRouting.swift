import AppKit
import Foundation
import UserNotifications

/// Picks which Claude project a request belongs to, and learns from every choice.
/// Each project keeps a word profile (word → weight). Naming a project always wins;
/// otherwise the best-scoring profile wins if it clearly beats the rest. When it can't tell, it asks.
struct ClaudeRouter: Codable, Equatable {
    struct Project: Codable, Equatable {
        var name: String
        var words: [String: Int] = [:]
    }

    enum Decision: Equatable {
        case project(String)
        case newChat
        /// Not sure: ask the user to choose among these (plus "New chat").
        case ask([String])
    }

    var projects: [Project]

    /// A profile counts as trained once it has seen this many distinct words.
    static let trainedWords = 25

    func route(_ text: String) -> Decision {
        guard !projects.isEmpty else { return .newChat }
        let lower = text.lowercased()
        // 1. Named outright ("…for MATHS").
        let named = projects.filter { lower.range(of: "\\b\(NSRegularExpression.escapedPattern(for: $0.name.lowercased()))\\b", options: .regularExpression) != nil }
        if named.count == 1 { return .project(named[0].name) }
        if named.count > 1 { return .ask(named.map(\.name)) }

        // 2. Word profiles.
        let tokens = Self.tokens(text)
        let scores = projects.map { p in (p.name, tokens.reduce(0) { $0 + (p.words[$1] ?? 0) }) }.sorted { $0.1 > $1.1 }
        let best = scores[0], second = scores.count > 1 ? scores[1].1 : 0
        if best.1 >= 2 && best.1 >= second * 2 { return .project(best.0) }
        if best.1 > 0 { return .ask(scores.filter { $0.1 > 0 }.map(\.0)) }

        // 3. Nothing matches: a new chat, unless the profiles are still too new to be sure.
        let trained = projects.allSatisfy { $0.words.count >= Self.trainedWords }
        return trained ? .newChat : .ask(projects.map(\.name))
    }

    /// Strengthens a project's profile with the words of a request that went to it.
    mutating func learn(_ text: String, project: String) {
        guard let i = projects.firstIndex(where: { $0.name.caseInsensitiveCompare(project) == .orderedSame }) else { return }
        for t in Set(Self.tokens(text)) { projects[i].words[t, default: 0] += 1 }
    }

    /// Keeps the list in step with the names in Settings, preserving what each project has learned.
    mutating func sync(names: [String]) {
        projects = names.map { n in projects.first { $0.name.caseInsensitiveCompare(n) == .orderedSame } ?? Project(name: n) }
    }

    static let stopwords: Set<String> = ["the", "and", "for", "with", "that", "this", "make", "write", "create", "draft", "please", "about",
                                          "document", "doc", "file", "into", "from", "using", "use", "claude", "opus", "sonnet", "haiku",
                                          "low", "medium", "high", "effort", "usage", "save", "documents", "folder", "can", "you", "want",
                                          "need", "new", "chat", "project", "some", "over", "years", "give", "then", "them", "your", "mine",
                                          "what", "how", "will", "should", "could", "would", "just", "also", "like", "model"]

    static func tokens(_ text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stopwords.contains($0) && Int($0) == nil }
            .map { $0.hasSuffix("s") && $0.count > 4 ? String($0.dropLast()) : $0 }
    }

    // MARK: Storage

    static var fileURL: URL { AppGroup.containerURL.appendingPathComponent("claude-projects.json") }

    static func load(names: [String]) -> ClaudeRouter {
        var r = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(ClaudeRouter.self, from: $0) } ?? ClaudeRouter(projects: [])
        r.sync(names: names)
        return r
    }

    func save() {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? e.encode(self).write(to: Self.fileURL, options: .atomic)
    }
}

/// What to ask Claude for, read from the request: model ("opus", "sonnet 5.5"…) and effort ("low usage", "high effort").
enum ClaudeRequestOptions {
    static func model(in text: String, default fallback: String) -> String {
        let lower = text.lowercased()
        for family in ["opus", "sonnet", "haiku"] where lower.contains(family) {
            let version = lower.range(of: "\(family)\\s*(\\d+(?:\\.\\d+)?)", options: .regularExpression)
                .map { String(lower[$0]).replacingOccurrences(of: family, with: "").trimmingCharacters(in: .whitespaces) }
            return family.capitalized + (version.map { " " + $0 } ?? "")
        }
        return fallback
    }

    static func effort(in text: String, default fallback: String?) -> String? {
        let lower = text.lowercased()
        for e in ["low", "medium", "high"] {
            if lower.range(of: "\\b\(e)\\s+(effort|usage|thinking)\\b", options: .regularExpression) != nil { return e.capitalized }
        }
        return fallback
    }
}

/// After a request goes to Claude, watches Downloads and moves documents you download into Documents.
@MainActor
final class DownloadsMover {
    static let shared = DownloadsMover()
    private var timer: Timer?
    private var since = Date()
    private var until = Date()
    private var known: Set<String> = []
    var onMoved: ((URL) -> Void)?

    static let extensions: Set<String> = ["docx", "doc", "pdf", "md", "txt", "pptx", "xlsx", "csv", "html", "rtf", "odt"]

    private var downloads: URL? { AppGroup.realHome?.appendingPathComponent("Downloads") }
    private var documents: URL? { AppGroup.realHome?.appendingPathComponent("Documents") }

    /// Watch for the next `minutes` minutes.
    func watch(minutes: Double = 45) {
        since = Date().addingTimeInterval(-5)
        until = Date().addingTimeInterval(minutes * 60)
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scan() }
        }
    }

    private func scan() {
        guard Date() < until, let downloads, let documents else { timer?.invalidate(); timer = nil; return }
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: downloads, includingPropertiesForKeys: [.creationDateKey, .fileSizeKey])) ?? []
        for f in files where Self.extensions.contains(f.pathExtension.lowercased()) && !known.contains(f.path) {
            let v = try? f.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
            guard let created = v?.creationDate, created >= since, (v?.fileSize ?? 0) > 0 else { continue }
            known.insert(f.path)
            let target = unique(documents.appendingPathComponent(f.lastPathComponent))
            do {
                try fm.moveItem(at: f, to: target)
                onMoved?(target)
                notify(target)
            } catch {
                known.insert(f.path)
            }
        }
    }

    private func unique(_ url: URL) -> URL {
        var u = url, n = 2
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        while FileManager.default.fileExists(atPath: u.path) {
            u = url.deletingLastPathComponent().appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return u
    }

    private func notify(_ url: URL) {
        let c = UNMutableNotificationContent()
        c.title = "Saved to Documents"
        c.body = url.lastPathComponent
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "moved-\(url.lastPathComponent)", content: c, trigger: nil))
    }
}
