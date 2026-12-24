import Foundation

/// Small rules that decide how Buddy handles a message: when to think harder, when it's being corrected,
/// and the get-to-know-you questions.
enum BuddySmarts {
    /// Planning and advice questions get Qwen's step-by-step thinking; everything else stays fast.
    static func needsThinking(_ text: String) -> Bool {
        let t = text.lowercased()
        let patterns = [
            #"\bplan (my|the|out|for)\b"#, #"\b(study|revision|exam) (plan|schedule|strategy|timetable)\b"#,
            #"\bhow (should|do|can) i (revise|study|prepare|improve|manage|balance|fit|get better)\b"#,
            #"\b(prioriti[sz]e|organi[sz]e my|what should i (focus|do|study) (on|first|next))\b"#,
            #"\b(advice|strategy|suggest a|help me (plan|decide|figure))\b"#, #"\bwhy (do|am|did) i\b"#,
            #"\b(review|analy[sz]e) my (week|scores|habits|progress)\b"#,
        ]
        return patterns.contains { t.range(of: $0, options: .regularExpression) != nil }
    }

    /// "no, I meant…", "that's wrong", "not that, …": the previous message was misread.
    static func isCorrection(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespaces)
        // "no thanks", "no worries", "no problem" are politeness, not corrections.
        if t.range(of: #"^no[,.! ]*(thanks|thank you|worries|problem|need|it'?s fine|that'?s fine)"#, options: .regularExpression) != nil { return false }
        let patterns = [
            #"^(no|nope|nah|wrong)\b[,.! ]"#, #"^no$"#, #"\bi meant\b"#, #"\bi said\b"#, #"\bthat'?s (wrong|not (right|what i))"#,
            #"^not that\b"#, #"\byou (got it wrong|misunderstood|did it wrong|added the wrong)\b"#, #"\bwhat i meant\b"#,
        ]
        return patterns.contains { t.range(of: $0, options: .regularExpression) != nil }
    }

    /// The bullet saved in the Corrections note.
    static func correctionFact(misread: String, correction: String) -> String {
        "When they said “\(misread.prefix(160))”, they meant: “\(correction.prefix(200))”"
    }

    struct Question { let topic: String; let label: String; let text: String }

    static let onboarding: [Question] = [
        .init(topic: "About me", label: "Name and year", text: "What should I call you, and what grade or year are you in?"),
        .init(topic: "Studies", label: "Subjects", text: "Which subjects are you doing?"),
        .init(topic: "Studies", label: "Exams", text: "When are your big exams, roughly which dates?"),
        .init(topic: "Goals", label: "Target results", text: "What results are you aiming for?"),
        .init(topic: "Routines", label: "Sleep", text: "What time do you usually wake up and go to sleep?"),
        .init(topic: "Routines", label: "Regular commitments", text: "When are your tuition classes or other regular commitments?"),
        .init(topic: "Habits", label: "Best study time", text: "When do you study best: morning, afternoon or night?"),
        .init(topic: "Goals", label: "Other goals", text: "Anything outside studies you want to get better at?"),
        .init(topic: "Preferences", label: "How Buddy talks", text: "How should I talk to you: short and direct, or more detailed?"),
        .init(topic: "About me", label: "Anything else", text: "Anything else I should know about you?"),
    ]

    static func wantsOnboarding(_ text: String) -> Bool {
        text.range(of: #"\b(get to know me|ask me (some )?questions about me|learn about me|onboard(ing)?)\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func isSkip(_ text: String) -> Bool {
        ["skip", "pass", "next", "idk", "i don't know", "dont know", "don't know", "-"].contains(text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)))
    }

    static func isStop(_ text: String) -> Bool {
        ["stop", "quit", "enough", "that's all", "later", "cancel", "done"].contains(text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)))
    }

    /// Fixes what the model copied word-for-word from the message: "The physics class at 7.30 pm for the next 4 weeks"
    /// becomes "Physics class 7:30pm" repeated on that weekday for 4 weeks.
    static func tidy(_ action: AssistantAction, now: Date) -> AssistantAction {
        switch action {
        case .add(let day, let title):
            var t = title
            if let r = t.range(of: #"\s*\b(for|over)\s+(the\s+)?(next\s+)?(\d+|two|three|four|five|six)\s+(weeks?|days?)\b"#, options: [.regularExpression, .caseInsensitive]),
               let d = AssistantAction.resolveDay(day, now: now) {
                let m = String(t[r]).lowercased()
                let words = ["two": 2, "three": 3, "four": 4, "five": 5, "six": 6]
                let n = m.range(of: #"\d+"#, options: .regularExpression).flatMap { Int(m[$0]) }
                    ?? words.first { m.contains($0.key) }?.value ?? 1
                t.removeSubrange(r)
                let cal = TimeZoneConfig.calendar
                if m.contains("week") {
                    // The last of N weekly copies, counting the first one on the day they named.
                    let until = cal.date(byAdding: .day, value: 7 * (n - 1), to: d)!
                    return .addRepeat(weekdays: [cal.component(.weekday, from: d)], until: until, title: cleanTitle(t))
                }
                return .addRepeat(weekdays: nil, until: cal.date(byAdding: .day, value: n - 1, to: d)!, title: cleanTitle(t))
            }
            return .add(day: day, title: cleanTitle(t))
        case .addRepeat(let w, let until, let title): return .addRepeat(weekdays: w, until: until, title: cleanTitle(title))
        default: return action
        }
    }

    /// "the new physics class at 7.30 pm slot" → "Physics class 7:30pm".
    static func cleanTitle(_ s: String) -> String {
        var t = " " + s.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ".\"“”'"))) + " "
        let fixes: [(String, String)] = [
            (#"(?i)\b(\d{1,2})[.:](\d{2})\s*(am|pm)\b"#, "$1:$2$3"), (#"(?i)\b(\d{1,2})\s+(am|pm)\b"#, "$1$2"),
            (#"(?i)\s(on|every)\s+(mondays?|tuesdays?|wednesdays?|thursdays?|fridays?|saturdays?|sundays?)\b"#, " "),
            (#"(?i)\s(slot|session)\s"#, " "), (#"(?i)^\s*(add|schedule|put|please)\s+"#, " "),
            (#"(?i)^\s*(the|a|an|my|new|this)\s+"#, " "), (#"(?i)^\s*(the|a|an|my|new|this)\s+"#, " "),
            (#"\s{2,}"#, " "),
        ]
        for (p, r) in fixes { t = t.replacingOccurrences(of: p, with: r, options: .regularExpression) }
        t = t.trimmingCharacters(in: .whitespaces)
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    /// "remove that", "undo it", "delete those": take back what Buddy just added.
    static func isUndoLast(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .range(of: #"^(please\s+)?(remove|delete|undo|cancel|take off|get rid of|scrap)\s+(that|it|this|those|them|what you (just )?added)$"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }
}
