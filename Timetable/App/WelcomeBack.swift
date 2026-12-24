import AppKit
import AVFoundation
import SwiftUI

/// The big "Welcome back" card that appears in the middle of the screen when you open your Mac after being away,
/// and (optionally) says it out loud.
@MainActor
final class WelcomeBack {
    static let shared = WelcomeBack()
    private var panel: NSPanel?
    private let synth = AVSpeechSynthesizer()

    static var speaks: Bool {
        get { UserDefaults.standard.object(forKey: "welcomeSpeaks") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "welcomeSpeaks") }
    }
    /// Butler-style wording: "Welcome back, sir."
    static var callsMeSir: Bool {
        get { UserDefaults.standard.bool(forKey: "welcomeSir") }
        set { UserDefaults.standard.set(newValue, forKey: "welcomeSir") }
    }
    static var voiceID: String {
        get { UserDefaults.standard.string(forKey: "welcomeVoice") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "welcomeVoice") }
    }
    static var voices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
            .sorted { ($0.quality.rawValue, $0.name) > ($1.quality.rawValue, $1.name) }
    }

    /// Starts the voice and makes the opening lines in advance (at launch and whenever the screen locks).
    /// With a store, it also writes a fresh one-liner about what you've been doing.
    func prepare(store: ScheduleStore? = nil) {
        Task {
            if let store, Self.humour { await makeQuip(store) }
            guard Self.speaks, NeuralVoice.installed else { return }
            var lines = [Self.nextOpener()]
            if let q = freshQuip?.text { lines.append(q) }
            await NeuralVoice.shared.prewarm(lines)
        }
    }

    /// "Show me now" in Settings: writes a new remark, then shows the card as if you'd been away 3 hours.
    func preview(store: ScheduleStore) async {
        if Self.humour { await makeQuip(store) }
        let c = WakeCheckIn.make(schedule: store.schedule, lastAwake: Date().addingTimeInterval(-3 * 3600), now: Date())
        show(c, away: 3 * 3600, store: store)
    }

    // MARK: A new line each time

    private var freshQuip: (text: String, made: Date)?

    /// The line written at lock time, used once.
    func takeFreshQuip() -> String? {
        defer { freshQuip = nil }
        guard let q = freshQuip, Date().timeIntervalSince(q.made) < 16 * 3600 else { return nil }
        return q.text
    }

    /// What you've been up to, in two versions: full detail for the local model, numbers only for the cloud.
    static func activity(_ store: ScheduleStore) -> (detail: String, numbers: String) {
        let now = Date(), cal = TimeZoneConfig.calendar
        let today = store.schedule.tasks.filter { $0.day == PlannerDay.key(now) }
        let done = today.filter(\.done), open = today.filter { !$0.done }
        let hour = cal.component(.hour, from: now)
        let screen = store.screenTime.todaySeconds / 3600
        let weekday = now.formatted(Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).weekday(.wide))
        let numbers = "It's \(weekday), \(hour):00. They're stepping away from the computer now. Today: \(done.count) tasks done, \(open.count) still open, "
            + String(format: "%.1f hours of screen time so far.", screen)
        var detail = numbers
        if !done.isEmpty { detail += " Done today: " + done.suffix(4).map(\.title).joined(separator: ", ") + "." }
        if !open.isEmpty { detail += " Still open: " + open.prefix(4).map(\.title).joined(separator: ", ") + "." }
        let apps = store.screenTime.topApps(on: now, limit: 2).map(\.0)
        if !apps.isEmpty { detail += " Mostly used: " + apps.joined(separator: " and ") + "." }
        return (detail, numbers)
    }

    static func quipPrompt(_ facts: String) -> String {
        """
        You are Buddy, a refined British AI butler who runs the user's Mac. Right after greeting them on their return, \
        you add ONE remark (max 22 words) about what they've been doing.

        Style: impeccably polite, formal diction, bone-dry deadpan. The humour comes from understatement and gentle sarcasm \
        delivered as if it were a routine status report, with quiet concern for their wellbeing underneath. \
        Think "calm system readout that happens to be judging you, kindly". Examples of the register (do not reuse them):
        - Screen time is at nine hours. I've taken the liberty of being mildly concerned.
        - Two tasks completed, six outstanding. A bold allocation of priorities, if I may say so.
        - It is past eleven. Sleep remains, as ever, an available option.

        Rules: original wording only, never quote films or use known catchphrases; no "sir"; no emojis, exclamation marks \
        or quotation marks; don't start with a greeting. Reply with the remark only.

        What they've been doing: \(facts)
        """
    }

    /// Writes the next remark: the local model if it's already loaded (sees task names), else the cloud (sees only numbers).
    private func makeQuip(_ store: ScheduleStore) async {
        let a = Self.activity(store)
        let avoid = GreetingHistory.recent(15)
        let extra = avoid.isEmpty ? "" : "\n\nAlready said recently, so say something clearly different (new angle, new wording):\n- " + avoid.joined(separator: "\n- ")
        var line = await store.assistant.quickLine(Self.quipPrompt(a.detail) + extra)
        if line == nil, CloudModel.ready { line = try? await CloudModel.chat(Self.quipPrompt(a.numbers) + extra) }
        guard var t = line?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        if let r = t.range(of: "</think>") { t = String(t[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines) }
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'"))
        // The greeting already says "Welcome back"; drop it if the model repeats it.
        if let r = t.range(of: #"^(welcome back|good (morning|afternoon|evening))[,.!:;\s—-]*"#, options: [.regularExpression, .caseInsensitive]) {
            t = String(t[r.upperBound...])
            t = t.prefix(1).uppercased() + t.dropFirst()
        }
        guard t.count > 5, t.count < 200, !t.contains("\n"), !GreetingHistory.used(t) else { return }
        if !".!?".contains(t.last!) { t += "." }
        freshQuip = (t, Date())
    }

    /// Speaks the opener straight from the audio made at lock time, while the rest is being made, so there's no pause.
    private func sayGreeting(_ g: Greeting) {
        synth.stopSpeaking(at: .immediate); NeuralVoice.shared.stop()
        let rest = String(g.spoken.dropFirst(g.title.count)).trimmingCharacters(in: .whitespaces)
        Task {
            guard NeuralVoice.installed else { sayWithMac(SpeechText.normalize(g.spoken)); return }
            if let q = g.quip { Task { await NeuralVoice.shared.prewarm([q]) } }
            guard await NeuralVoice.shared.speak(g.title) else { sayWithMac(SpeechText.normalize(g.spoken)); return }
            if !rest.isEmpty { _ = await NeuralVoice.shared.speakLong(rest) }
        }
    }

    func say(_ text: String) {
        synth.stopSpeaking(at: .immediate); NeuralVoice.shared.stop()
        Task {
            if NeuralVoice.installed, await NeuralVoice.shared.speak(text) { return }
            sayWithMac(SpeechText.normalize(text))
        }
    }

    private func sayWithMac(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        if let v = AVSpeechSynthesisVoice(identifier: Self.voiceID) { u.voice = v }
        u.rate = 0.5
        synth.speak(u)
    }

    func show(_ c: WakeCheckIn, away: TimeInterval, store: ScheduleStore, messages: MessageDigest.Summary = .init(), briefing: [String] = []) {
        panel?.close()
        var greeting = Self.greeting(c, away: away, now: store.now)
        if !messages.isEmpty {
            greeting = Greeting(title: greeting.title, line: greeting.line, spoken: greeting.spoken + " " + messages.spoken, quip: greeting.quip)
        }
        if !briefing.isEmpty {
            greeting = Greeting(title: greeting.title, line: greeting.line, spoken: greeting.spoken + " " + briefing.joined(separator: " "), quip: greeting.quip)
        }
        let view = WelcomeCard(check: c, greeting: greeting, away: away, messages: messages, briefing: briefing, close: { [weak self] in self?.dismiss() })
            .environment(store).font(.buddy(14))
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
                        styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        p.titleVisibility = .hidden; p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true; p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.backgroundColor = .clear; p.isOpaque = false; p.hasShadow = true
        let host = NSHostingView(rootView: view.font(.buddy(14)))
        p.contentView = host
        p.setContentSize(host.fittingSize)
        p.center()
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.35; p.animator().alphaValue = 1 }
        panel = p
        NSSound(named: "Glass")?.play()
        if Self.speaks { sayGreeting(greeting) }
        GreetingHistory.add(greeting.title)
        if let q = greeting.quip { GreetingHistory.add(q) }
        summoned = false
        // Write the next one now, so the following greeting is new too.
        prepare(store: store)
    }

    /// Set when you called Buddy over rather than coming back to the Mac: greets without "you were away".
    var summoned = false

    func dismiss() {
        synth.stopSpeaking(at: .word); NeuralVoice.shared.stop(); NeuralVoice.shared.stop(); NeuralVoice.shared.stop()
        guard let p = panel else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; p.animator().alphaValue = 0 }, completionHandler: { p.close() })
        panel = nil
    }

    struct Greeting { let title: String; let line: String; let spoken: String; var quip: String? = nil }

    static func firstName() -> String {
        NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
    }

    static func awayText(_ s: TimeInterval) -> String {
        let m = Int(s / 60)
        if m < 60 { return "\(m) minutes" }
        let h = m / 60
        if h < 24 { return h == 1 ? "an hour" : "\(h) hours" }
        return h / 24 == 1 ? "a day" : "\(h / 24) days"
    }

    static func greeting(_ c: WakeCheckIn, away: TimeInterval, now: Date) -> Greeting {
        let hour = TimeZoneConfig.calendar.component(.hour, from: now)
        let part = hour < 12 ? "Good morning" : hour < 17 ? "Good afternoon" : "Good evening"
        let name = callsMeSir ? "sir" : firstName()
        _ = part; _ = name
        let summoned = WelcomeBack.shared.summoned
        let title = Self.takeOpener(summoned: summoned, longAway: away > 6 * 3600)
        var bits: [String] = []
        if !c.missed.isEmpty { bits.append("\(c.missed.count) task\(c.missed.count == 1 ? "" : "s") came due while you were away") }
        if !c.yesterday.isEmpty { bits.append("\(c.yesterday.count) left from yesterday") }
        if let next = c.upcoming.first {
            bits.append("next up is \(next.title) at \(TimeFormat.clock(c.times[next.id]?.start ?? 0))")
        } else if c.untimedLeft > 0 {
            bits.append("\(c.untimedLeft) task\(c.untimedLeft == 1 ? "" : "s") still open today")
        }
        let line = bits.isEmpty ? "You're all clear right now." : bits.joined(separator: ", ").prefix(1).uppercased() + bits.joined(separator: ", ").dropFirst() + "."
        let offer = callsMeSir && !c.isEmpty ? " Shall I bring up the planner?" : ""
        let remark = humour ? (WelcomeBack.shared.takeFreshQuip() ?? quip(c, away: away, hour: hour)) : nil
        let joke = remark.map { " " + $0 } ?? ""
        // The title is spoken on its own first: its audio is made in advance, so the greeting starts the moment you unlock.
        let awayBit = summoned || away < 60 ? " " : " " + [
            "You were away for \(awayText(away)).", "You've been gone \(awayText(away)).", "\(awayText(away).prefix(1).uppercased() + awayText(away).dropFirst()) since I last saw you.",
            "That was \(awayText(away)) away.", "You stepped out for \(awayText(away)).",
        ].randomElement()! + " "
        return Greeting(title: title, line: line, spoken: "\(title)\(joke)\(awayBit)\(line)\(offer)", quip: remark)
    }

    /// Dry, friendly one-liners (written for Buddy). On by default.
    static var humour: Bool {
        get { UserDefaults.standard.object(forKey: "welcomeHumour") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "welcomeHumour") }
    }

    static func quip(_ c: WakeCheckIn, away: TimeInterval, hour: Int) -> String? {
        let pool: [String]
        if hour >= 23 || hour < 5 {
            pool = ["It is rather late. I'd recommend sleep, though I suspect the recommendation will be noted and ignored.",
                    "Working past midnight again. I've logged it under habits worth discussing.",
                    "The hour is unreasonable. I mention it purely for the record."]
        } else if c.missed.count >= 3 {
            pool = ["Several tasks came due in your absence. I did not take the liberty of doing them.",
                    "A few deadlines passed while you were out. They went quietly, which is more than can be said for the backlog.",
                    "I held the fort. The fort has compiled a short list of grievances."]
        } else if away > 8 * 3600 {
            pool = ["All systems maintained overnight. Coffee, regrettably, remains outside my remit.",
                    "Everything is exactly where you left it, including the unfinished business.",
                    "I trust you rested. I spent the night monitoring, which I'm told is my idea of fun."]
        } else if c.isEmpty && c.untimedLeft == 0 {
            pool = ["Your list is entirely clear. I've double-checked, as it seemed improbable.",
                    "Nothing outstanding. I'd savour it; these moments are statistically rare.",
                    "All quiet. Either you're remarkably organised, or something is about to go wrong."]
        } else if !c.yesterday.isEmpty {
            pool = ["Yesterday's tasks have carried over. They appear to be quite attached to you.",
                    "A few items from yesterday are still with us. I'm keeping them comfortable."]
        } else if away < 30 * 60 {
            pool = ["Back so soon. I'd barely finished tidying.",
                    "A short break. Efficient, if slightly suspicious.",
                    "Welcome to the second half. Very little has changed, by design."]
        } else {
            pool = ["All systems nominal. Mostly.",
                    "I've kept an eye on things. Nothing caught fire, which I'm counting as a success.",
                    "Status report: everything in order, give or take your to-do list."]
        }
        return GreetingHistory.pick(pool)
    }

    // MARK: Openers that don't repeat

    /// Opening lines for this time of day. `{n}` is your name (or "sir"); lines are never reused until all have been said.
    static func openerPool(hour: Int, summoned: Bool, longAway: Bool) -> [String] {
        var pool: [String]
        if summoned {
            pool = ["At your service, {n}.", "You rang, {n}?", "Here, {n}. What do you need?", "Present and listening, {n}.",
                    "Reporting for duty, {n}.", "Right here, {n}.", "Ready when you are, {n}.",
                    "Summoned and accounted for, {n}.", "Online and attentive, {n}.", "How can I help, {n}?", "I'm listening, {n}.",
                    "Standing by, {n}.", "At once, {n}.", "Yes, {n}?", "You called, {n}. Here's where things stand."]
        } else {
            pool = ["Welcome back, {n}.", "Good to see you, {n}.", "There you are, {n}.", "Back at it, {n}.", "Hello again, {n}.",
                    "Nice to have you back, {n}.", "Systems are up, {n}.", "Ah, {n}. Right on time.", "Glad you're back, {n}.",
                    "All yours again, {n}.", "Hello, {n}. Picking up where we left off."]
        }
        switch hour {
        case 5..<12:
            pool += ["Good morning, {n}.", "Morning, {n}.", "Rise and shine, {n}.", "A fresh morning, {n}.", "Top of the morning, {n}.",
                     "Morning, {n}. The day is all yours.", "Good morning, {n}. Let's make it a good one."]
        case 12..<17:
            pool += ["Good afternoon, {n}.", "Afternoon, {n}.", "Good afternoon, {n}. Halfway through the day.",
                     "Afternoon, {n}. Plenty of day left.", "Hello, {n}. A fine afternoon for getting things done."]
        case 17..<22:
            pool += ["Good evening, {n}.", "Evening, {n}.", "Good evening, {n}. Winding down or gearing up?",
                     "Evening, {n}. The day's nearly done.", "Good evening, {n}. One more push?"]
        default:
            pool += ["Burning the midnight oil, {n}?", "Up late, {n}.", "Still awake, {n}?", "Evening shift, {n}?", "The night owl returns, {n}."]
        }
        if longAway && !summoned { pool += ["Long time no see, {n}.", "Back after a good while, {n}.", "There you are, {n}. It's been a bit."] }
        return pool
    }

    private static var queuedOpener: (text: String, key: String)?

    /// Picks (and remembers) the next opener so its audio can be made ahead of time.
    static func nextOpener(summoned: Bool = false, longAway: Bool = false) -> String {
        let hour = TimeZoneConfig.calendar.component(.hour, from: Date())
        let key = "\(hour / 6)-\(summoned)"
        if let q = queuedOpener, q.key == key { return q.text }
        let name = callsMeSir ? "sir" : firstName()
        let raw = GreetingHistory.pick(openerPool(hour: hour, summoned: summoned, longAway: longAway)) ?? "Hello, {n}."
        let text = name.isEmpty ? raw.replacingOccurrences(of: ", {n}", with: "").replacingOccurrences(of: " {n}", with: "")
                                : raw.replacingOccurrences(of: "{n}", with: name)
        queuedOpener = (text, key)
        return text
    }

    static func takeOpener(summoned: Bool, longAway: Bool) -> String {
        defer { queuedOpener = nil }
        return nextOpener(summoned: summoned, longAway: longAway)
    }
}

/// Every greeting line Buddy has said, so it doesn't say the same one twice.
enum GreetingHistory {
    private static let key = "greetingsUsed"
    private static var all: [String] {
        get { UserDefaults.standard.stringArray(forKey: key) ?? [] }
        set { UserDefaults.standard.set(Array(newValue.suffix(400)), forKey: key) }
    }
    private static func norm(_ s: String) -> String {
        let first = NSFullUserName().split(separator: " ").first.map { String($0).lowercased() } ?? ""
        var t = " " + s.lowercased().filter { $0.isLetter || $0 == " " } + " "
        for n in ["sir", first] where !n.isEmpty { t = t.replacingOccurrences(of: " \(n) ", with: " ") }
        return t.split(separator: " ").joined(separator: " ")
    }
    static func used(_ s: String) -> Bool { all.contains(norm(s)) }
    static func add(_ s: String) { var a = all; a.removeAll { $0 == norm(s) }; a.append(norm(s)); all = a }
    static func recent(_ n: Int) -> [String] { Array(all.suffix(n)) }

    /// A line not said before; once every line has been used, the ones said longest ago come back first.
    static func pick(_ pool: [String]) -> String? {
        let normed = pool.map { $0.replacingOccurrences(of: ", {n}", with: "").replacingOccurrences(of: " {n}", with: "") }
        let fresh = pool.indices.filter { !used(normed[$0]) }
        if let i = fresh.randomElement() { return pool[i] }
        let order = all
        return pool.indices.min { (order.firstIndex(of: norm(normed[$0])) ?? -1) < (order.firstIndex(of: norm(normed[$1])) ?? -1) }.map { pool[$0] }
    }
}

private struct WelcomeCard: View {
    @Environment(ScheduleStore.self) private var store
    let check: WakeCheckIn
    let greeting: WelcomeBack.Greeting
    let away: TimeInterval
    var messages = MessageDigest.Summary()
    var briefing: [String] = []
    let close: () -> Void
    @State private var ticked: Set<UUID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text(greeting.title).font(.buddy(28))
                    Text("Away for \(WelcomeBack.awayText(away)) · \(greeting.line)").font(.buddy(20)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button { close() } label: { Image(systemName: "xmark.circle.fill").font(.buddy(22)).foregroundStyle(.secondary) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }
            if !briefing.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("TODAY").font(.buddyBold(12)).foregroundStyle(.secondary)
                    ForEach(briefing, id: \.self) { Text($0).font(.buddy(14)) }
                }
            }
            if !messages.isEmpty { messageSection }
            if !check.missed.isEmpty { section("While you were away", check.missed, tickable: true) }
            if !check.yesterday.isEmpty { section("Left from yesterday", Array(check.yesterday.prefix(5)), tickable: true) }
            if !check.upcoming.isEmpty { section("Coming up", Array(check.upcoming.prefix(4)), tickable: false) }
            HStack {
                Spacer()
                Button("Let's go") { close() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(26)
        .frame(width: 520)
        .background(Color(hex: "#0B0C0E").opacity(0.94), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color(hex: "#C9D3DC").opacity(0.18)))
    }

    private func section(_ title: String, _ tasks: [PlannerTask], tickable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.buddyBold(12)).foregroundStyle(.secondary)
            ForEach(tasks) { t in
                HStack(spacing: 10) {
                    if tickable {
                        Button {
                            store.toggleTask(id: t.id)
                            if ticked.contains(t.id) { ticked.remove(t.id) } else { ticked.insert(t.id) }
                        } label: {
                            Image(systemName: ticked.contains(t.id) ? "checkmark.circle.fill" : "circle")
                                .font(.buddy(20)).foregroundStyle(ticked.contains(t.id) ? .green : .secondary)
                        }.buttonStyle(.plain)
                    } else {
                        Image(systemName: "clock").foregroundStyle(.blue)
                    }
                    Text(t.title).font(.buddy(14).weight(.medium)).strikethrough(ticked.contains(t.id))
                    Spacer()
                    Text(check.label(t)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}


private extension WelcomeCard {
    var messageSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Messages").font(.buddy(15)).foregroundStyle(.secondary)
            ForEach(messages.byApp, id: \.app) { group in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: Self.symbol(group.app)).frame(width: 20).foregroundStyle(Color(hex: "#C9D3DC"))
                    Text(group.app).fontWeight(.semibold)
                    Text("\(group.items.count)").monospacedDigit().foregroundStyle(.secondary)
                    Text(MessageDigest.senders(group.items).prefix(3).joined(separator: ", "))
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .font(.buddy(15))
            }
        }
    }

    static func symbol(_ app: String) -> String {
        switch app {
        case "Gmail": "envelope.fill"
        case "Instagram": "camera.fill"
        case "Telegram": "paperplane.fill"
        default: "message.fill"
        }
    }
}
