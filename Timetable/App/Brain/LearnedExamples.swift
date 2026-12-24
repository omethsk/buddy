import Foundation

/// Worked examples from the user's own corrections and button picks, kept in the "Examples" note.
/// The ones closest to a new message are shown to the model, which copies an example far better than it follows a rule.
enum LearnedExamples {
    static let note = "Examples"
    private static let arrow = " → "
    private static let filler: Set<String> = ["the", "a", "an", "my", "to", "on", "at", "in", "for", "of", "and", "i", "it", "me", "please", "no", "meant"]

    /// The bullet to save, or nil if nothing here changes the planner.
    static func fact(message: String, actions: [AssistantAction]) -> String? {
        let lines = actions.compactMap(commandLine)
        guard !lines.isEmpty else { return nil }
        let oneLine = message.replacingOccurrences(of: "\n", with: " ").prefix(160)
        return "\(oneLine)\(arrow)\(lines.joined(separator: " ; "))"
    }

    /// The saved examples closest to `message`, best first, as prompt text. Empty when none are related.
    static func prompt(from facts: [String], for message: String, limit: Int = 5) -> String {
        let wanted = words(message)
        let ranked = facts.enumerated().compactMap { i, f -> (Int, Int, String, String)? in
            guard let r = f.range(of: arrow) else { return nil }
            let said = String(f[..<r.lowerBound])
            let shared = words(said).intersection(wanted).count
            return shared > 0 ? (shared, i, said, String(f[r.upperBound...])) : nil
        }
        .sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 > $1.1 }
        .prefix(limit)
        return ranked.map { "Message: \($0.2)\n" + $0.3.replacingOccurrences(of: " ; ", with: "\n") }.joined(separator: "\n\n")
    }

    static func commandLine(_ a: AssistantAction) -> String? {
        switch a {
        case .add(let day, let title): return "add | \(day) | \(title)"
        case .addRepeat(let weekdays, let until, let title):
            let date = PlannerDay.key(until)
            guard let weekdays else { return "add | daily until \(date) | \(title)" }
            let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
            let days = weekdays.sorted().filter { (1...7).contains($0) }.map { names[$0 - 1] }.joined(separator: " and ")
            return "add | every \(days) until \(date) | \(title)"
        case .remove(let day, let title): return "remove | \(day) | \(title)"
        case .removeEvery(let title): return "remove | every week | \(title)"
        case .done(let title): return "done | \(title)"
        case .remind(let when, let what): return "remind | \(when) | \(what)"
        case .focus(let minutes, let title): return "focus | \(minutes) | \(title)"
        default: return nil
        }
    }

    private static func words(_ s: String) -> Set<String> {
        Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)).subtracting(filler)
    }
}
