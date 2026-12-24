import Foundation

/// Rewrites text the way a person would say it before it goes to the voice:
/// "11:30" → "eleven thirty", "4/7/2026" → "the fourth of July, twenty twenty-six",
/// "077 123 4567" → "oh double seven, one two three, four five six seven", "Mr." → "Mister",
/// "P.A.D.P" → "P A D P", plus your own pronunciations ("Methuka = Meh-thoo-ka").
enum SpeechText {
    /// Extra "Written = Spoken" pairs, from Buddy's "Pronunciations" note.
    nonisolated(unsafe) static var custom: [(String, String)] = []

    static func normalize(_ input: String) -> String {
        var s = input
        for (w, say) in custom where !w.isEmpty {
            s = s.replacingOccurrences(of: #"\b"# + NSRegularExpression.escapedPattern(for: w) + #"\b"#, with: say,
                                       options: [.regularExpression, .caseInsensitive])
        }
        s = titles(s)
        s = phones(s)
        s = isoDates(s)
        s = slashDates(s)
        s = wordDates(s)
        s = times(s)
        s = ordinals(s)
        s = years(s)
        s = money(s)
        s = initials(s)
        s = s.replacingOccurrences(of: " & ", with: " and ")
            .replacingOccurrences(of: #"(\d)\s*%"#, with: "$1 percent", options: .regularExpression)
            .replacingOccurrences(of: #"\b(\d+)\)\.?"#, with: "$1.", options: .regularExpression)   // "1)." → "1."
        return s
    }

    // MARK: Numbers in words

    private static let spell: NumberFormatter = {
        let f = NumberFormatter(); f.numberStyle = .spellOut; f.locale = Locale(identifier: "en_GB"); return f
    }()
    static func words(_ n: Int) -> String { spell.string(from: NSNumber(value: n)) ?? String(n) }

    static func ordinal(_ n: Int) -> String {
        let w = words(n)
        let fixes = [("one", "first"), ("two", "second"), ("three", "third"), ("five", "fifth"), ("eight", "eighth"),
                     ("nine", "ninth"), ("twelve", "twelfth")]
        for (a, b) in fixes where w.hasSuffix(a) { return String(w.dropLast(a.count)) + b }
        if w.hasSuffix("y") { return String(w.dropLast()) + "ieth" }
        return w + "th"
    }

    /// 2026 → "twenty twenty-six", 2005 → "two thousand and five", 1999 → "nineteen ninety-nine", 1900 → "nineteen hundred".
    static func year(_ y: Int) -> String {
        if y >= 2000 && y < 2010 { return y == 2000 ? "two thousand" : "two thousand and " + words(y - 2000) }
        guard y >= 1100 && y < 2100 else { return words(y) }
        let hi = y / 100, lo = y % 100
        if lo == 0 { return words(hi) + " hundred" }
        return words(hi) + " " + (lo < 10 ? "oh " + words(lo) : words(lo))
    }

    private static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                                 "October", "November", "December"]

    private static func date(day: Int, month: Int, year y: Int?) -> String {
        guard (1...12).contains(month), (1...31).contains(day) else { return "" }
        var out = "the \(ordinal(day)) of \(months[month - 1])"
        if let y { out += ", " + year(y) }
        return out
    }

    // MARK: Rules

    /// Runs `transform` on every match of `pattern`; returning nil keeps the original.
    private static func replace(_ s: String, _ pattern: String, options: NSRegularExpression.Options = [],
                                _ transform: ([String]) -> String?) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return s }
        let ns = s as NSString
        var out = "", last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let groups = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += transform(groups) ?? groups[0]
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    private static func titles(_ s: String) -> String {
        let t = [("Mr", "Mister"), ("Mrs", "Missus"), ("Ms", "Miz"), ("Dr", "Doctor"), ("Prof", "Professor"), ("Rev", "Reverend"),
                 ("St", "Saint"), ("Sgt", "Sergeant"), ("Capt", "Captain"), ("Hon", "Honourable")]
        var s = s
        for (a, b) in t { s = s.replacingOccurrences(of: #"\b"# + a + #"\.(?=\s)"#, with: b, options: .regularExpression) }
        return s.replacingOccurrences(of: #"\bvs\.?(?=\s)"#, with: "versus", options: .regularExpression)
            .replacingOccurrences(of: #"\be\.g\."#, with: "for example", options: .regularExpression)
            .replacingOccurrences(of: #"\bi\.e\."#, with: "that is", options: .regularExpression)
            .replacingOccurrences(of: #"\betc\."#, with: "etcetera", options: .regularExpression)
    }

    /// Phone numbers read digit by digit in their groups: "oh double seven, one two three, four five six seven".
    private static func phones(_ s: String) -> String {
        replace(s, #"(?<![\w/:.])(\+\d{1,3}[\s-]?)?\(?0?\d{2,4}\)?[\s-]\d{3}[\s-]?\d{3,4}(?![\w/:])|(?<![\w/:.])(\+?\d{10,12})(?![\w/:.])"#) { g in
            let raw = g[0]
            var groups = raw.components(separatedBy: CharacterSet(charactersIn: " -()")).filter { !$0.isEmpty }
            if groups.count == 1 {
                // An unbroken run: split like a local number (3-3-4) after any country code.
                var d = groups[0], lead = ""
                if d.hasPrefix("+") { lead = String(d.prefix(3)); d = String(d.dropFirst(3)) }
                if d.count == 9 { d = "0" + d }
                let a = d.prefix(3), b = d.dropFirst(3).prefix(3), c = d.dropFirst(6)
                groups = (lead.isEmpty ? [] : [lead]) + [String(a), String(b), String(c)].filter { !$0.isEmpty }
            }
            return groups.map(sayDigits).joined(separator: ", ")
        }
    }

    static func sayDigits(_ group: String) -> String {
        var out: [String] = []
        if group.hasPrefix("+") { out.append("plus") }
        let digits = group.filter(\.isNumber).map { Int(String($0))! }
        let name = { (d: Int) in d == 0 ? "oh" : words(d) }
        var i = 0
        while i < digits.count {
            var run = 1
            while i + run < digits.count, digits[i + run] == digits[i] { run += 1 }
            if run == 3 { out.append("triple " + name(digits[i])); i += 3 }
            else if run >= 2 { out.append("double " + name(digits[i])); i += 2 }
            else { out.append(name(digits[i])); i += 1 }
        }
        return out.joined(separator: " ")
    }

    /// 2026-07-04
    private static func isoDates(_ s: String) -> String {
        replace(s, #"\b(\d{4})-(\d{1,2})-(\d{1,2})\b"#) { g in
            let r = date(day: Int(g[3])!, month: Int(g[2])!, year: Int(g[1])!); return r.isEmpty ? nil : r
        }
    }

    /// 4/7/2026 or 4.7.26 — day first, as in the UK (switches to month-first only when the day would be > 12).
    private static func slashDates(_ s: String) -> String {
        replace(s, #"\b(\d{1,2})[/.](\d{1,2})[/.](\d{2}|\d{4})\b"#) { g in
            var d = Int(g[1])!, m = Int(g[2])!
            var y = Int(g[3])!
            if y < 100 { y += 2000 }
            if m > 12 && d <= 12 { swap(&d, &m) }
            let r = date(day: d, month: m, year: y); return r.isEmpty ? nil : r
        }
    }

    /// "4 July 2026", "4th of July, 2026", "July 4, 2026", "July 4th".
    private static func wordDates(_ s: String) -> String {
        let mon = #"(Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|June?|July?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)\.?"#
        func idx(_ m: String) -> Int? {
            months.firstIndex { $0.lowercased().hasPrefix(m.lowercased().prefix(3)) }.map { $0 + 1 }
        }
        var s = replace(s, #"\b(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?"# + mon + #"(?:,?\s+(\d{4}))?\b"#, options: .caseInsensitive) { g in
            guard let m = idx(g[2]) else { return nil }
            let r = date(day: Int(g[1])!, month: m, year: Int(g[3])); return r.isEmpty ? nil : r
        }
        s = replace(s, #"\b"# + mon + #"\s+(\d{1,2})(?:st|nd|rd|th)?(?:,?\s+(\d{4}))?\b"#, options: .caseInsensitive) { g in
            guard let m = idx(g[1]) else { return nil }
            let r = date(day: Int(g[2])!, month: m, year: Int(g[3])); return r.isEmpty ? nil : r
        }
        return s
    }

    /// 11:30 → "eleven thirty", 9:05 → "nine oh five", 7:00 → "seven o'clock", 22:15 → "ten fifteen p m", 9.30am → "nine thirty a m".
    private static func times(_ s: String) -> String {
        replace(s, #"\b(\d{1,2})[:.](\d{2})\s*([ap])\.?\s?m\.?(?![a-z])|\b(\d{1,2}):(\d{2})\b|\b(\d{1,2})\s*([ap])\.?m\.?(?![a-z])"#, options: .caseInsensitive) { g in
            var h: Int, m: Int, mer: String?
            if !g[1].isEmpty { h = Int(g[1])!; m = Int(g[2])!; mer = g[3].lowercased() }
            else if !g[4].isEmpty { h = Int(g[4])!; m = Int(g[5])!; mer = nil }
            else { h = Int(g[6])!; m = 0; mer = g[7].lowercased() }
            guard h < 24, m < 60 else { return nil }
            var suffix = ""
            if let mer { suffix = mer == "a" ? " a m" : " p m" }
            else if h > 12 { h -= 12; suffix = " p m" }
            else if h == 0 { h = 12; suffix = " a m" }
            if h > 12, mer != nil { h -= 12 }
            let mins = m == 0 ? (mer == nil && suffix.isEmpty ? " o'clock" : "") : m < 10 ? " oh " + words(m) : " " + words(m)
            return words(h) + mins + suffix
        }
    }

    /// 1st, 22nd, 3rd → words.
    private static func ordinals(_ s: String) -> String {
        replace(s, #"\b(\d{1,3})(st|nd|rd|th)\b"#) { g in ordinal(Int(g[1])!) }
    }

    /// Years on their own ("in 2026", "'26").
    private static func years(_ s: String) -> String {
        var s = replace(s, #"(?<![\d,.])\b(1[1-9]\d{2}|20\d{2})\b(?![\d,.]\d)"#) { g in year(Int(g[1])!) }
        s = replace(s, #"[‘'’](\d{2})\b"#) { g in "twenty " + words(Int(g[1])!) }
        return s
    }

    /// Rs. 1,500 / LKR 1500 / $20 / £5.
    private static func money(_ s: String) -> String {
        var s = replace(s, #"\b(?:Rs\.?|LKR)\s?([\d,]+)(?:\.(\d{2}))?"#, options: .caseInsensitive) { g in
            guard let n = Int(g[1].replacingOccurrences(of: ",", with: "")) else { return nil }
            return words(n) + " rupees" + (g[2].isEmpty || g[2] == "00" ? "" : " and " + words(Int(g[2])!) + " cents")
        }
        s = replace(s, #"([$£€])([\d,]+)(?:\.(\d{2}))?"#) { g in
            guard let n = Int(g[2].replacingOccurrences(of: ",", with: "")) else { return nil }
            let unit = ["$": "dollars", "£": "pounds", "€": "euros"][g[1]] ?? ""
            return words(n) + " " + unit + (g[3].isEmpty || g[3] == "00" ? "" : " " + words(Int(g[3])!))
        }
        return s
    }

    /// "P.A.D.P" or "P. A. D. P." → "P A D P", so the voice says the letters instead of guessing a word.
    private static func initials(_ s: String) -> String {
        replace(s, #"\b(?:[A-Z]\.\s?){2,}[A-Z]?\.?"#) { g in
            g[0].filter(\.isLetter).map(String.init).joined(separator: " ") + (g[0].last == " " ? " " : "")
        }
    }

    // MARK: Your pronunciations

    /// Lines like "- Methuka = Meh-thoo-ka" (dated bullets from the Brain vault are fine too).
    static func loadCustom(from noteText: String) {
        custom = noteText.components(separatedBy: .newlines).compactMap { line in
            var t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("- ") || t.hasPrefix("* ") else { return nil }
            t = String(t.dropFirst(2))
            t = t.replacingOccurrences(of: #"\s*\(\d{4}-\d{2}-\d{2}\)$"#, with: "", options: .regularExpression)
            t = t.replacingOccurrences(of: #"^\d{4}-\d{2}-\d{2}:?\s*"#, with: "", options: .regularExpression)
            let parts = t.components(separatedBy: " = ")
            guard parts.count == 2 else { return nil }
            return (parts[0].trimmingCharacters(in: .whitespaces), parts[1].trimmingCharacters(in: .whitespaces))
        }
        .sorted { $0.0.count > $1.0.count }
    }
}
