import Foundation

/// Requests the AI has already worked out once. Saying the same thing again (same words, any case or punctuation)
/// replays the same planner changes straight away, without waiting for the model.
/// Requests that name a fixed date are not kept, since replaying them later would be wrong.
@MainActor
enum LearnedShortcuts {
    static let note = "Learned shortcut"
    private static var url: URL { AppGroup.containerURL.appendingPathComponent("shortcuts.json") }
    private static var cache: [String: [String]]?
    private static let limit = 300

    static func key(_ message: String) -> String {
        message.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    private static func load() -> [String: [String]] {
        if let cache { return cache }
        let c = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: [String]].self, from: $0) } ?? [:]
        cache = c
        return c
    }

    static func save(message: String, actions: [AssistantAction]) {
        let lines = actions.compactMap(LearnedExamples.commandLine)
        // Only fully replayable sets: every action has a command form and none pins a calendar date.
        guard !lines.isEmpty, lines.count == actions.count,
              !lines.contains(where: { $0.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil }) else { return }
        let k = key(message)
        guard k.split(separator: " ").count >= 2 else { return }
        var all = load()
        all[k] = lines
        if all.count > limit { all = Dictionary(uniqueKeysWithValues: all.shuffled().prefix(limit).map { ($0.key, $0.value) }) }
        cache = all
        if let d = try? JSONEncoder().encode(all) { try? d.write(to: url, options: .atomic) }
    }

    static func actions(for message: String, now: Date) -> [AssistantAction]? {
        guard let lines = load()[key(message)] else { return nil }
        let acts = AssistantAction.parse(lines.joined(separator: "\n")).actions
        return acts.isEmpty ? nil : acts
    }

    static func forgetAll() {
        cache = [:]
        try? FileManager.default.removeItem(at: url)
    }
}
