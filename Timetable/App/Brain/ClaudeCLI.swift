import CoreGraphics
import Foundation

/// Runs Claude jobs in the background with Claude Code (bundled with the Claude app), no screen needed.
/// Works while the Mac is locked; reports each step as it goes and returns the files it made.
enum ClaudeCLI {
    struct Result { let summary: String; let files: [URL] }

    static var binary: URL? {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/claude-code")
        let fm = FileManager.default
        let found = (try? fm.subpathsOfDirectory(atPath: root.path))?
            .filter { $0.hasSuffix("claude.app/Contents/MacOS/claude") }
            .map { root.appendingPathComponent($0) }
            .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
                    > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        return found?.first
    }

    static var screenLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    static func jobFolder(for request: String) -> URL {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HHmm"
        let name = request.prefix(40).components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted).joined()
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Buddy Jobs/\(f.string(from: Date())) \(name)".trimmingCharacters(in: .whitespaces))
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `progress` gets short lines like "Reading logo.png" as Claude works.
    /// The CLI wants an alias ("opus") or an id ("claude-opus-5-5"), not the menu name ("Opus 5.5").
    static func cliModel(_ name: String) -> String {
        let n = name.lowercased()
        if n.hasPrefix("claude-") { return n }
        for family in ["opus", "sonnet", "haiku", "fable"] where n.contains(family) { return family }
        return n
    }

    static func run(_ request: String, model: String?, progress: @escaping @MainActor (String) -> Void) async throws -> Result {
        guard let bin = binary else { throw NSError(domain: "Buddy", code: 1, userInfo: [NSLocalizedDescriptionKey: "I couldn't find Claude Code inside the Claude app."]) }
        let dir = jobFolder(for: request)
        let prompt = """
        \(request)

        You're working for the user on their Mac while they're away, from their phone. Find any files they mention yourself \
        (try ~/Desktop, ~/Documents, ~/Downloads, or `mdfind`). Save every finished deliverable (documents as .docx or .pdf, \
        graphics as .png) into this folder: \(dir.path). Don't ask questions; make sensible choices. \
        You have no email access: never read, search or send email or use Mail, Gmail or osascript. \
        End with one or two plain sentences saying what you made.
        """
        let p = Process()
        p.executableURL = bin
        var args = ["-p", prompt, "--output-format", "stream-json", "--verbose", "--permission-mode", "acceptEdits",
                    "--allowedTools", "Read,Write,Edit,Glob,Grep,Bash,WebSearch,WebFetch", "--add-dir", NSHomeDirectory(),
                    // No email: no connectors at all (Gmail etc.), and no shell routes to Mail or sending mail.
                    "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
                    "--disallowedTools", "Bash(osascript:*),Bash(mail:*),Bash(sendmail:*),Bash(mailx:*),Bash(open mailto:*),Bash(open -a Mail:*),Bash(*Library/Mail*),Read(~/Library/Mail/**)"]
        if let model, !model.isEmpty { args += ["--model", cliModel(model)] }
        p.arguments = args
        p.currentDirectoryURL = dir
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe(); p.standardInput = FileHandle.nullDevice
        try p.run()

        var summary = ""
        for try await line in out.fileHandleForReading.bytes.lines {
            guard let d = line.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
            if j["type"] as? String == "result" { summary = (j["result"] as? String) ?? summary; continue }
            guard j["type"] as? String == "assistant", let msg = j["message"] as? [String: Any],
                  let content = msg["content"] as? [[String: Any]] else { continue }
            for c in content where c["type"] as? String == "tool_use" {
                if let s = describe(c["name"] as? String ?? "", c["input"] as? [String: Any] ?? [:]) { await progress(s) }
            }
        }
        p.waitUntilExit()
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
        if summary.isEmpty { summary = p.terminationStatus == 0 ? "Done." : "Claude stopped with an error." }
        return Result(summary: summary.trimmingCharacters(in: .whitespacesAndNewlines), files: files)
    }

    private static func describe(_ tool: String, _ i: [String: Any]) -> String? {
        let file = { (k: String) in ((i[k] as? String) ?? "").components(separatedBy: "/").last ?? "" }
        switch tool {
        case "Read": return "Reading \(file("file_path"))"
        case "Write": return "Writing \(file("file_path"))"
        case "Edit": return "Editing \(file("file_path"))"
        case "Glob", "Grep": return "Looking for files"
        case "WebSearch": return "Searching the web"
        case "WebFetch": return "Reading a web page"
        case "Bash": return (i["description"] as? String).map { String($0.prefix(60)) } ?? "Working"
        default: return nil
        }
    }
}
