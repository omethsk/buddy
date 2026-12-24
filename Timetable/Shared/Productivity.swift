import Foundation

/// One past paper result, e.g. Physics · 2023 Paper 2 · 68%.
struct PaperScore: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var day: String
    var subject: String
    var paper: String
    var percent: Double
    /// Topics that went badly, as you described them.
    var weakTopics: [String] = []

    /// "68%", "68", "34/50", "34 out of 50" → 68.
    static func parsePercent(_ text: String) -> Double? {
        let t = text.lowercased().replacingOccurrences(of: "out of", with: "/")
        if let m = t.range(of: #"(\d+(?:\.\d+)?)\s*/\s*(\d+(?:\.\d+)?)"#, options: .regularExpression) {
            let nums = t[m].split(separator: "/").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            if nums.count == 2, nums[1] > 0 { return (nums[0] / nums[1] * 100).rounded() }
        }
        if let m = t.range(of: #"\d+(?:\.\d+)?"#, options: .regularExpression), let v = Double(t[m]), v >= 0, v <= 100 { return v }
        return nil
    }
}

enum PaperStats {
    /// Per subject: latest scores (oldest first), average, and change between the first and last of the recent ones.
    static func summary(_ scores: [PaperScore], recent: Int = 5) -> [(subject: String, recent: [Double], average: Double, trend: Double, weak: [String])] {
        let bySubject = Dictionary(grouping: scores) { $0.subject.capitalized }
        return bySubject.keys.sorted().map { s in
            let list = bySubject[s]!.sorted { $0.day < $1.day }
            let last = Array(list.suffix(recent).map(\.percent))
            let avg = last.reduce(0, +) / Double(max(last.count, 1))
            let trend = (last.last ?? 0) - (last.first ?? 0)
            // Topics named more than once are the real weak spots; otherwise the latest ones.
            let counts = Dictionary(list.flatMap(\.weakTopics).map { ($0.lowercased(), 1) }, uniquingKeysWith: +)
            let repeated = counts.filter { $0.value > 1 }.sorted { $0.value > $1.value }.map(\.key)
            let weak = repeated.isEmpty ? Array(list.last?.weakTopics.prefix(3) ?? []) : Array(repeated.prefix(3))
            return (s, last, avg, trend, weak)
        }
    }
}

enum HabitStreak {
    /// Consecutive days, counting back from today (or yesterday if today isn't done yet), on which a task with
    /// this title was done. Days without the task don't break the streak; a day where it was left undone does.
    static func days(for title: String, tasks: [PlannerTask], today: String) -> Int {
        let matching = tasks.filter { $0.title.caseInsensitiveCompare(title) == .orderedSame && $0.day <= today }
        let byDay = Dictionary(grouping: matching, by: \.day)
        var streak = 0
        for day in byDay.keys.sorted(by: >) {
            let done = byDay[day]!.allSatisfy(\.done)
            if day == today && !done { continue }
            if !done { break }
            streak += 1
        }
        return streak
    }
}

/// A finished focus session, kept for the weekly picture.
struct FocusEntry: Codable, Equatable, Sendable {
    var day: String
    var title: String
    var minutes: Int
}
