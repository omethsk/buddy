import AppKit

/// Things Buddy can do on the Mac besides opening apps: run your Shortcuts, change the volume, control music.
/// Shortcuts is the big one: anything you can build there, Buddy can run by name.
enum ComputerControl {
    /// Your shortcut names, read once per launch (the `shortcuts` tool is slow).
    nonisolated(unsafe) private static var cached: [String]?

    static func shortcutNames() -> [String] {
        if let cached { return cached }
        let out = run("/usr/bin/shortcuts", ["list"])
        let names = out.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        cached = names
        return names
    }

    /// Runs the shortcut whose name best matches; returns its exact name, or nil if there's none.
    static func runShortcut(_ name: String) -> String? {
        guard let exact = ActionCheck.matches(name, in: shortcutNames()).first else { return nil }
        DispatchQueue.global().async { _ = run("/usr/bin/shortcuts", ["run", exact]) }
        return exact
    }

    /// "up", "down", "mute", "unmute" or a level 0–100. Returns a label, or nil if it didn't understand.
    static func volume(_ change: String) -> String? {
        let c = change.lowercased().trimmingCharacters(in: .whitespaces)
        let script: String, label: String
        if c.contains("unmute") { script = "set volume without output muted"; label = "Unmuted" }
        else if c.contains("mute") { script = "set volume with output muted"; label = "Muted" }
        else if c.contains("up") || c.contains("louder") { script = "set volume output volume ((output volume of (get volume settings)) + 15)"; label = "Volume up" }
        else if c.contains("down") || c.contains("quieter") || c.contains("lower") { script = "set volume output volume ((output volume of (get volume settings)) - 15)"; label = "Volume down" }
        else if let r = c.range(of: #"\d+"#, options: .regularExpression), let n = Int(c[r]) {
            let v = max(0, min(100, n)); script = "set volume output volume \(v)"; label = "Volume \(v)%"
        } else { return nil }
        return appleScript(script) ? label : nil
    }

    /// "play", "pause", "next", "previous" for Spotify if it's open, else Music.
    static func media(_ command: String) -> String? {
        let c = command.lowercased()
        let verb = c.contains("next") || c.contains("skip") ? "next track"
            : c.contains("prev") || c.contains("back") ? "previous track"
            : c.contains("pause") || c.contains("stop") ? "pause"
            : c.contains("play") || c.contains("resume") ? "play" : nil
        guard let verb else { return nil }
        let spotify = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.spotify.client" }
        let app = spotify ? "Spotify" : "Music"
        guard appleScript("tell application \"\(app)\" to \(verb)") else { return nil }
        return "\(app): \(verb)"
    }

    private static func appleScript(_ source: String) -> Bool {
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        return error == nil
    }

    private static func run(_ path: String, _ args: [String]) -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
