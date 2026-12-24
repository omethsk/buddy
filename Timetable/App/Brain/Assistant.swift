import CoreGraphics
import AppKit
import Foundation
import Observation

/// The local assistant: answers with Gemma (via LM Studio), reads its Markdown memory before every
/// answer, writes new facts back after every chat, keeps a daily journal and reflects on it weekly.
@Observable @MainActor
final class Assistant {
    struct Turn: Identifiable, Equatable {
        let id = UUID()
        let fromUser: Bool
        var text: String
        var note: String? = nil
        /// Quick replies shown as buttons under the message.
        var choices: [String] = []
        /// A file from the Mac this reply offers (sent to the phone app).
        var file: URL? = nil
    }

    private(set) var turns: [Turn] = []
    private(set) var busy = false
    private(set) var status: String?
    /// Facts learned in the last chat, shown briefly under the answer.
    private(set) var lastLearned: [String] = []
    private(set) var vaultURL: URL

    enum ModelState: Equatable { case unknown, ready, loading, asleep }
    /// Whether Gemma is in memory. It unloads after the idle time and loads again when you start typing.
    private(set) var modelState: ModelState = .unknown
    @ObservationIgnored private var lastUse = Date()
    @ObservationIgnored private var idleTimer: Timer?
    @ObservationIgnored private var loadTask: Task<Void, Error>?
    @ObservationIgnored private var working = 0

    @ObservationIgnored private weak var store: ScheduleStore?
    @ObservationIgnored private var scoped: URL?
    @ObservationIgnored private var index: [String: [Double]] = [:]
    @ObservationIgnored private var reflecting = false
    /// Which get-to-know-you question is waiting for an answer, if any.
    @ObservationIgnored private var onboardingStep: Int?
    @ObservationIgnored private var digesting = false
    @ObservationIgnored private var studying = false
    @ObservationIgnored private var lastStudyTry: Date?
    private static let studiedKey = "macStudyLastDay"
    private static let digestedKey = "brainDigestedDays"

    private static let bookmarkKey = "brainVaultBookmark"
    private static let reflectedKey = "brainLastReflection"
    static var defaultVault: URL { AppGroup.containerURL.appendingPathComponent("Brain", isDirectory: true) }

    init() {
        vaultURL = Self.defaultVault
        if let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &stale),
               u.startAccessingSecurityScopedResource() {
                vaultURL = u
                scoped = u
            }
        }
    }

    var vault: BrainVault { BrainVault(root: vaultURL) }

    func start(store: ScheduleStore) {
        self.store = store
        ReadAloud.startWatching()
        SpeechText.loadCustom(from: vault.read("Pronunciations") ?? "")
        vault.prepare()
        loadIndex()
        catchUpJournal()
        Watches.shared.assistant = self
        Watches.shared.start()
        CheckWaker.shared.start()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.unloadIfIdle(); await self?.digestIfDue(); await self?.studyIfDue() }
        }
        Task { await refreshModelState() }
    }

    // MARK: Model memory

    private func refreshModelState() async {
        if CloudModel.runsEverything { modelState = .ready; return }
        guard let m = try? await local.chatModelKey() else { modelState = .unknown; return }
        if modelState != .loading { modelState = m.loaded_instances.isEmpty ? .asleep : .ready }
    }

    /// Called when you click into the Ask box: start loading so it's ready by the time you hit Return.
    func warmUp() {
        lastUse = Date()
        guard store?.theme.assistantOn == true, !CloudModel.runsEverything else { return }
        Task { try? await ensureLoaded() }
    }

    /// Loads the model if it's not in memory; concurrent callers share one load.
    private func ensureLoaded() async throws {
        lastUse = Date()
        if let t = loadTask { return try await t.value }
        let t = Task { @MainActor in
            defer { loadTask = nil }
            let wasAsleep = modelState == .asleep
            if wasAsleep { modelState = .loading }
            do {
                if try await local.ensureLoaded() { modelState = .loading }
                modelState = .ready
            } catch {
                modelState = wasAsleep ? .asleep : .unknown
                throw error
            }
        }
        loadTask = t
        try await t.value
    }

    /// Runs model work, keeping the model loaded (and the idle clock reset) while it happens.
    /// Seconds since the last key press or mouse move.
    nonisolated static var idleSeconds: Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// Background jobs (nightly digest, Mac study, weekly reflection) only run when you've stepped away, so loading the
    /// 7 GB model never lags what you're doing, and they unload it straight after unless you were already chatting.
    private func backgroundAllowed() -> Bool { Self.idleSeconds >= 180 && working == 0 && !busy }
    private func unloadAfterBackground(wasAsleep: Bool) async {
        guard wasAsleep, working == 0, !busy else { return }
        if await model.unload() { modelState = .asleep }
    }

    private func using<T>(_ work: () async throws -> T) async throws -> T {
        working += 1
        defer { working -= 1; lastUse = Date() }
        if !CloudModel.runsEverything { try await ensureLoaded() }
        return try await work()
    }

    private func unloadIfIdle() async {
        // Cloud mode: nothing should sit in RAM; unload anything Buddy left in LM Studio.
        if CloudModel.runsEverything {
            if working == 0, loadTask == nil, (try? await local.chatModelKey())?.loaded_instances.isEmpty == false { _ = await local.unload() }
            return
        }
        guard let theme = store?.theme, theme.assistantIdleUnloadMinutes > 0, working == 0, loadTask == nil,
              Date().timeIntervalSince(lastUse) >= Double(theme.assistantIdleUnloadMinutes) * 60 else { return }
        await refreshModelState()
        guard modelState == .ready else { return }
        if await model.unload() { modelState = .asleep }
    }

    /// Unloads the model straight away to give its memory back; it reloads the next time you type.
    func unloadNow() async {
        // Let a load that's under way finish, then unload it.
        if let loadTask { _ = try? await loadTask.value }
        guard working == 0 else { return }
        await refreshModelState()
        guard modelState == .ready else { return }
        if await model.unload() { modelState = .asleep }
    }

    /// A short line from the local model, only if it's already in memory (never loads it just for this).
    func quickLine(_ prompt: String) async -> String? {
        await refreshModelState()
        guard modelState == .ready, !busy else { return nil }
        return try? await model.chat([.init(role: "user", content: prompt)], temperature: 0.95, maxTokens: 80)
    }

    /// LM Studio, used only when Groq isn't doing everything (or as the offline fallback).
    private var local: LocalModel {
        let t = store?.theme ?? Theme.current
        return LocalModel(server: t.assistantServer, model: t.assistantModel)
    }

    /// Whichever model does the thinking: Groq when "Use cloud for everything" is on, else the local model.
    private var model: Brain { Brain(local: local) }

    struct Brain {
        let local: LocalModel
        func chat(_ messages: [LocalModel.Message], temperature: Double = 0.4, maxTokens: Int = 500, think: Bool = false) async throws -> String {
            if CloudModel.runsEverything {
                return try await CloudModel.chat(messages: messages, temperature: temperature, maxTokens: think ? max(maxTokens, 900) : maxTokens)
            }
            return try await local.chat(messages, temperature: temperature, maxTokens: maxTokens, think: think)
        }
        /// Memory search uses on-device embeddings when LM Studio is around; otherwise it falls back to keyword search.
        func embed(_ texts: [String]) async -> [[Double]]? {
            CloudModel.runsEverything ? nil : await local.embed(texts)
        }
        func unload() async -> Bool { await local.unload() }
    }

    // MARK: Vault location

    func chooseVault() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Use as Brain"
        p.message = "Pick a folder (or an Obsidian vault) for the assistant's notes."
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let u = p.url,
              let data = try? u.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) else { return }
        scoped?.stopAccessingSecurityScopedResource()
        _ = u.startAccessingSecurityScopedResource()
        scoped = u
        UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        let old = vault
        vaultURL = u
        copyNotes(from: old.root, to: u)
        vault.prepare()
        index = [:]
        loadIndex()
    }

    func resetVaultLocation() {
        scoped?.stopAccessingSecurityScopedResource()
        scoped = nil
        UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
        vaultURL = Self.defaultVault
        vault.prepare()
        index = [:]
        loadIndex()
    }

    /// Brings existing notes along when the vault moves (never overwrites).
    private func copyNotes(from: URL, to: URL) {
        let fm = FileManager.default
        guard from.standardizedFileURL != to.standardizedFileURL, let e = fm.enumerator(at: from, includingPropertiesForKeys: nil) else { return }
        for case let f as URL in e where f.pathExtension == "md" {
            let rel = String(f.standardizedFileURL.path.dropFirst(from.standardizedFileURL.path.count + 1))
            let dest = to.appendingPathComponent(rel)
            try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: dest.path) { try? fm.copyItem(at: f, to: dest) }
        }
    }

    func openInObsidian() {
        var c = URLComponents(string: "obsidian://open")!
        c.queryItems = [URLQueryItem(name: "path", value: vault.url(for: "Home").path)]
        if let u = c.url, NSWorkspace.shared.urlForApplication(toOpen: u) != nil {
            NSWorkspace.shared.open(u)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([vault.url(for: "Home")])
        }
    }

    func revealInFinder() { NSWorkspace.shared.activateFileViewerSelecting([vault.url(for: "Home")]) }

    // MARK: Chat

    func clear() { turns = []; lastLearned = []; status = nil; pendingClaude = nil }

    /// Files offered as choices after a send-me request.
    var offeredFiles: [URL] = []
    /// A message waiting on "Did you mean …?".
    @ObservationIgnored private var pendingTypo: (original: String, fixed: String, unsure: [TypoFixer.Fix])?
    static let failedNote = "Couldn't answer"
    static let cloudNote = "Fast reply (Groq)"
    static let carryOverChoice = "Carry over leftovers"
    static let moveRestChoice = "Move the rest to tomorrow"

    /// A message from Buddy that isn't a reply (morning briefing, evening wrap-up).
    func say(_ text: String, choices: [String] = []) {
        turns.append(Turn(fromUser: false, text: text, choices: choices))
    }

    /// Reads Claude's latest answer from the Claude app and adds its steps to the planner.
    private func importClaudePlan(store: ScheduleStore) async -> [String] {
        status = "Reading Claude's answer…"
        defer { status = nil }
        guard let plan = ClaudeDriver.readLatestReply() else {
            return ["Couldn't read an answer from the Claude app (open the chat with the plan first)"]
        }
        let prompt = """
        Turn this plan into planner commands. Output only command lines, at most 15, nothing else.
        add | day | task title (day is today, tomorrow, a weekday name, or yyyy-MM-dd; keep times like "7pm" in the title)
        add | daily until yyyy-MM-dd | task title (for something repeated every day)
        Today is \(Self.dayName(store.now)) \(PlannerDay.key(store.now)). Keep titles short (under 8 words).

        Plan:
        \(plan.prefix(3500))
        """
        guard let raw = try? await using({ try await model.chat([.init(role: "user", content: prompt)], temperature: 0, maxTokens: 500) }) else {
            return ["Couldn't reach the local model to read the plan"]
        }
        let adds = AssistantAction.parse(raw).actions.filter { if case .add = $0 { true } else if case .addRepeat = $0 { true } else { false } }
        let done = apply(Array(adds.prefix(15)), store: store)
        return done.isEmpty ? ["Claude's answer had no tasks I could add"] : ["From Claude's plan: " + done.joined(separator: "; ")]
    }

    /// A request waiting for you to say which Claude project it belongs in.
    @ObservationIgnored private var pendingClaude: String?

    /// "use Claude…", "in Claude", "ask Claude…": hand straight over without asking Gemma.
    nonisolated static func wantsClaude(_ text: String) -> Bool {
        text.range(of: #"\b(use|using|in|with|ask|via|on)\s+(the\s+)?claude\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private func projectNames(_ store: ScheduleStore) -> [String] {
        store.theme.claudeProjects.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Sends a request to the Claude app, in a project or a new chat, and remembers the choice.
    /// Set while a request from the phone is being handled.
    var fromPhone = false

    private func sendToClaude(_ request: String, project: String?, store: ScheduleStore) async -> String {
        if fromPhone || ClaudeCLI.screenLocked { return await sendToClaudeInBackground(request, store: store) }
        status = project.map { "Opening \($0) in Claude…" } ?? "Opening a new Claude chat…"
        defer { status = nil }
        let theme = store.theme
        let r = ClaudeDriver.Request(prompt: request, project: project,
                                     model: ClaudeRequestOptions.model(in: request, default: theme.claudeModel),
                                     effort: ClaudeRequestOptions.effort(in: request, default: theme.claudeEffort.isEmpty ? nil : theme.claudeEffort))
        do {
            let summary = try await ClaudeDriver.run(r)
            if let project {
                var router = ClaudeRouter.load(names: projectNames(store))
                router.learn(request.components(separatedBy: WhatsAppReader.marker)[0], project: project)
                router.save()
            }
            DownloadsMover.shared.onMoved = { [weak self] url in
                self?.turns.append(Turn(fromUser: false, text: "Saved “\(url.lastPathComponent)” to Documents.", note: "Moved from Downloads"))
            }
            DownloadsMover.shared.watch()
            return summary + ". When Claude's done, download the document and I'll move it into Documents."
        } catch {
            return error.localizedDescription
        }
    }

    /// Claude Code, no screen needed: live steps in `status`, finished files attached to the reply.
    private func sendToClaudeInBackground(_ request: String, store: ScheduleStore) async -> String {
        status = "Starting Claude…"
        defer { status = nil }
        do {
            let r = try await ClaudeCLI.run(request.components(separatedBy: WhatsAppReader.marker)[0],
                                            model: ClaudeRequestOptions.model(in: request, default: store.theme.claudeModel)) { [weak self] step in
                self?.status = step
            }
            for f in r.files.dropLast() { turns.append(Turn(fromUser: false, text: f.lastPathComponent, file: f)) }
            if let last = r.files.last {
                turns.append(Turn(fromUser: false, text: r.summary, note: "Saved in Documents/Buddy Jobs", file: last))
                return ""
            }
            return r.summary
        } catch {
            return error.localizedDescription
        }
    }

    /// Decides where a Claude request goes; either sends it or asks which project.
    /// Looking for things out in the world (hotels, flights, prices, places), not on the Mac or in the planner.
    static func isWebLookup(_ q: String) -> Bool {
        let s = q.lowercased()
        let words = Set(s.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let mine = ["my", "mine", "file", "files", "folder", "pdf", "document", "laptop", "mac", "task", "tasks", "planner", "timetable", "calendar", "whatsapp"]
        if mine.contains(where: { words.contains($0) }) { return false }
        let things = ["hotel", "hotels", "flight", "flights", "restaurant", "restaurants", "cafe", "cafes", "villa", "villas", "bungalow",
                      "bungalows", "resort", "resorts", "airbnb", "hostel", "hostels", "tickets", "ticket", "car", "cars", "phone", "phones",
                      "laptop", "laptops", "price", "prices", "deals", "places", "shops", "rent", "rental", "booking"]
        let money = ["lkr", "rs", "usd", "$", "under", "below", "cheap", "cheapest", "budget", "less than"]
        return things.contains(where: { words.contains($0) })
            && (money.contains(where: { $0.contains(" ") || $0 == "$" ? s.contains($0) : words.contains($0) })
                || s.hasPrefix("find") || s.hasPrefix("search") || s.hasPrefix("look for") || s.contains(" near "))
    }

    /// "find me some hotels in nuwara eliya under 50k lkr" → "hotels in nuwara eliya under 50k lkr".
    static func searchQuery(_ q: String) -> String {
        var s = q.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        for p in ["can you ", "could you ", "please ", "buddy ", "find me ", "search for ", "look for ", "look up ", "find ", "search ", "get me ", "show me ", "some ", "a few "] where s.hasPrefix(p) {
            s = String(s.dropFirst(p.count))
        }
        return s
    }

    private func routeToClaude(_ request: String, routeBy: String? = nil, store: ScheduleStore) async {
        let router = ClaudeRouter.load(names: projectNames(store))
        switch router.route(routeBy ?? request) {
        case .project(let p):
            let t = await sendToClaude(request, project: p, store: store); if !t.isEmpty { turns.append(Turn(fromUser: false, text: t)) }
        case .newChat:
            let t = await sendToClaude(request, project: nil, store: store); if !t.isEmpty { turns.append(Turn(fromUser: false, text: t)) }
        case .ask(let options):
            pendingClaude = request
            turns.append(Turn(fromUser: false, text: "Which Claude project should this go in?", choices: options + ["New chat"]))
        }
    }

    /// What Buddy last asked back, so the next reply can be read as its answer.
    private var pendingFollowUp: String?

    /// "Keep checking…" watches. Returns true if one of them handled it.
    private func runSkills(_ q: String) async -> Bool {
        // "Keep checking until … and let me know" for anything else on the web.
        if Watches.isWatchRequest(q) || Watches.isListRequest(q) || Watches.isStopRequest(q) {
            status = "Looking into it…"
            let r = await Watches.shared.handle(q)
            status = nil
            reply(r.text, r.choices, from: q)
            return true
        }
        return false
    }

    private func reply(_ text: String, _ choices: [String], from q: String) {
        say(text, choices: choices)
        if choices.isEmpty, text.trimmingCharacters(in: .whitespaces).hasSuffix("?") { pendingFollowUp = q }
    }

    /// Rewrites a loosely worded message into the plain form Buddy's skills read, using the last few turns
    /// for context ("same but for saturday", "can i get seats for that on the 26th?"). nil = not a skill.
    private func understand(_ q: String) async -> String? {
        let l = q.lowercased()
        guard q.count > 6, l.range(of: #"^(hi|hey|hello|yo|thanks?|ok)\b"#, options: .regularExpression) == nil else { return nil }
        let recent = turns.dropLast().suffix(6).map { ($0.fromUser ? "User: " : "Buddy: ") + $0.text.prefix(200) }.joined(separator: "\n")
        let today = Date().formatted(.dateTime.weekday(.wide).day().month(.wide).year())
        let prompt = """
        Today is \(today). You route messages for Buddy, a Mac assistant. Buddy has one skill:
        WATCH: keep checking something on the web every day and tell the user when it happens (stock, prices, releases, results…).
        Recent conversation:
        \(recent)
        New message: "\(q)"
        If the new message (read with the conversation, fixing typos) is asking for this skill, rewrite it as one plain request:
        WATCH → "keep checking <what> and let me know when <condition>".
        Reply with ONLY JSON: {"skill": "watch" | "none", "request": "..."}
        """
        guard let text = try? await CloudModel.chat(messages: [.init(role: "user", content: prompt)], temperature: 0, maxTokens: 120),
              let j = Watches.json(text), let skill = j["skill"] as? String, skill != "none",
              let r = j["request"] as? String, !r.isEmpty else { return nil }
        return r
    }

    func ask(_ question: String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy, let store else { return }
        turns.append(Turn(fromUser: true, text: q))
        busy = true
        status = nil
        lastLearned = []
        let vocab = TypoFixer.vocabulary(extra: store.schedule.tasks.suffix(300).map(\.title) + store.schedule.blocks.map(\.title))
        Task {
            defer { busy = false; fromPhone = false }
            var q = q
            if let reply = Watches.shared.answer(q) { say(reply); return }
            // Answering a question Buddy just asked ("Which day should I check…?" → "december 26th"): put the
            // original request and the answer together and carry on.
            if let earlier = pendingFollowUp {
                pendingFollowUp = nil
                if await runSkills(earlier + " " + q) { return }
            }
            // "ok", "thanks", "cool" — just an acknowledgement, nothing to look up.
            if pendingTypo == nil, onboardingStep == nil, pendingClaude == nil,
               turns.dropLast().last(where: { !$0.fromUser })?.choices.isEmpty ?? true,
               q.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
                .range(of: #"^(ok(ay)?|k|kk|okie|alright|all right|cool|nice|great|good|sure|thanks?|thank you|thx|ty|got it|perfect|awesome|sounds good|noted|👍)( (thanks?|thank you|buddy|man|bro))?$"#, options: .regularExpression) != nil {
                say(["Great 👍", "Anytime!", "👍", "Sounds good."].randomElement()!)
                return
            }
            // "Download the pictures sent today in the Instagram chat 'stupid mf'".
            if let ig = InstagramSaver.wanted(in: q, now: store.now) {
                status = "Opening Instagram…"
                do {
                    let r = try await InstagramSaver.download(ig) { status = $0 }
                    status = nil
                    NSWorkspace.shared.activateFileViewerSelecting([r.folder])
                    say(r.count == 0 ? "I found photos in \(r.chat) but couldn't save them. Try again in a minute."
                        : "Saved \(r.count) \(r.count == 1 ? "photo" : "photos") from \(r.chat) to Downloads › Instagram › \(r.chat). I've opened the folder.")
                } catch {
                    status = nil
                    say(error.localizedDescription)
                }
                return
            }
            if await runSkills(q) { return }
            // Worded some other way? Let the AI work out whether it's one of Buddy's skills.
            if CloudModel.ready, let r = await understand(q), await runSkills(r) { return }
            // Answering "Did you mean …?"
            if let p = pendingTypo {
                pendingTypo = nil
                if q.lowercased().hasPrefix("yes") || q == p.fixed {
                    p.unsure.forEach(TypoFixer.learn); q = p.fixed
                } else if q.lowercased().hasPrefix("no") {
                    p.unsure.forEach(TypoFixer.reject); q = p.original
                }
            } else {
                let r = TypoFixer.fix(q, vocabulary: vocab)
                if !r.unsure.isEmpty {
                    pendingTypo = (q, r.text, r.unsure)
                    say("Did you mean “\(r.text)”?", choices: ["Yes", "No, I meant what I typed"])
                    return
                }
                if !r.fixes.isEmpty { q = r.text; status = "Read as “\(r.text)”" }
            }
            // "Pronounce Methuka as Meh-thoo-ka" / "say Royalists as Roy-a-lists".
            if let m = q.range(of: #"^(?:pronounce|say)\s+(.+?)\s+(?:as|like)\s+(.+?)[.!]?$"#, options: [.regularExpression, .caseInsensitive]) {
                let line = String(q[m])
                let parts = line.replacingOccurrences(of: #"^(?:pronounce|say)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
                    .components(separatedBy: CharacterSet.whitespaces).joined(separator: " ")
                if let r = parts.range(of: #"\s+(as|like)\s+"#, options: [.regularExpression, .caseInsensitive]) {
                    let written = parts[..<r.lowerBound].trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
                    let spoken = parts[r.upperBound...].trimmingCharacters(in: .init(charactersIn: ".!\"“”").union(.whitespaces))
                    var note = vault.read("Pronunciations") ?? "# Pronunciations\n\nHow Buddy says names and words. One per line: Written = Spoken.\n\n"
                    note = note.components(separatedBy: "\n").filter { !$0.lowercased().hasPrefix("- \(written.lowercased()) = ") }.joined(separator: "\n")
                    if !note.hasSuffix("\n") { note += "\n" }
                    note += "- \(written) = \(spoken)\n"
                    vault.write("Pronunciations", note)
                    SpeechText.loadCustom(from: note)
                    say("Got it. I'll say \(written) as “\(spoken)”.")
                    WelcomeBack.shared.say(written)
                    return
                }
            }
            // "Any notifications?" / "what messages do I have?"
            if q.lowercased().range(of: #"\b(notifications?|any (new )?messages|what messages|unread|missed messages)\b"#, options: .regularExpression) != nil {
                guard MessageDigest.canRead else {
                    say("I need Full Disk Access to see your notifications. Turn on Timetable in System Settings → Privacy & Security → Full Disk Access.")
                    return
                }
                let since = Date().addingTimeInterval(-6 * 3600)
                let m = await Task.detached { MessageDigest.since(since) }.value
                say(m.isEmpty ? "Nothing new from WhatsApp, Instagram or Telegram in the last 6 hours." : m.spoken.replacingOccurrences(of: "You have", with: "In the last 6 hours you got"))
                return
            }
            if ReadAloud.wantsStop(q) {
                ReadAloud.stop()
                say("Stopped.")
                return
            }
            if ReadAloud.wants(q) {
                status = "Reading the page…"
                let fresh = await ReadAloud.fromLastApp()
                status = nil
                let picked = [ReadAloud.last, fresh].compactMap { $0 }.first { ReadAloud.text(from: $0) != nil }
                guard let src = picked, let (text, label) = ReadAloud.text(from: src) else {
                    if !AXIsProcessTrusted() {
                        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                        say("I need Accessibility access to see what's selected. Turn on Timetable in System Settings → Privacy & Security → Accessibility, then try again.")
                    } else if let doc = fresh?.document ?? ReadAloud.last?.document, !FileManager.default.isReadableFile(atPath: doc.path(percentEncoded: false)) {
                        say("That PDF is inside another app's private folder (\(doc.lastPathComponent)), so macOS won't let me open it. Select the text with ⌘A first, or save the PDF to Downloads and open it from there.")
                    } else {
                        say("I couldn't see anything to read. Select some text (or open a PDF), then press ⌘⇧A and ask again.")
                    }
                    return
                }
                let mins = max(1, text.split(separator: " ").count / 160)
                say("Reading \(label) aloud (about \(mins) min). Say “stop” to stop.")
                ReadAloud.start(text)
                return
            }
            if MacStudy.wantsStudy(q) {
                status = "Looking over your day…"
                let r = await studyMac(day: store.now)
                status = nil
                say(r)
                return
            }
            // Get-to-know-you questions: each answer goes straight into memory.
            if let step = onboardingStep {
                await answerOnboarding(q, step: step)
                return
            }
            if BuddySmarts.wantsOnboarding(q) {
                onboardingStep = 0
                say("Great, \(BuddySmarts.onboarding.count) quick questions. Say “skip” to pass one or “stop” to finish early.\n\n" + BuddySmarts.onboarding[0].text)
                return
            }
            // "No, I meant…": remember what the earlier message really meant, so it's read right next time.
            if BuddySmarts.isCorrection(q), let misread = turns.dropLast().last(where: \.fromUser)?.text {
                let day = PlannerDay.key(store.now)
                if vault.remember(BuddySmarts.correctionFact(misread: misread, correction: q), in: "Corrections", on: day) {
                    vault.logChat("Corrected: “\(misread.prefix(80))” → “\(q.prefix(100))”", dayKey: day)
                }
            }
            // Answering "which project?": send the waiting request there.
            if let waiting = pendingClaude {
                pendingClaude = nil
                let lower = q.lowercased()
                if lower.contains("new chat") || lower == "new" || lower == "none" {
                    let t = await sendToClaude(waiting, project: nil, store: store); if !t.isEmpty { turns.append(Turn(fromUser: false, text: t)) }
                    return
                }
                if let p = projectNames(store).first(where: { lower.contains($0.lowercased()) }) {
                    let t = await sendToClaude(waiting, project: p, store: store); if !t.isEmpty { turns.append(Turn(fromUser: false, text: t)) }
                    return
                }
            }
            // Buttons under the briefing and wrap-up.
            if q == Self.carryOverChoice {
                let n = store.carryOverUnfinished(to: store.now)
                turns.append(Turn(fromUser: false, text: n == 0 ? "Nothing to carry over." : "Moved \(n) leftover task\(n == 1 ? "" : "s") to today."))
                return
            }
            if q == Self.moveRestChoice {
                let tomorrow = TimeZoneConfig.calendar.date(byAdding: .day, value: 1, to: store.now)!
                let n = store.carryOverUnfinished(to: tomorrow)
                turns.append(Turn(fromUser: false, text: n == 0 ? "Nothing left to move." : "Moved \(n) unfinished task\(n == 1 ? "" : "s") to tomorrow. Rest well!"))
                return
            }
            // Picking one of the files offered below ("2" or its name).
            if !offeredFiles.isEmpty {
                let lower = q.lowercased()
                let num = Int(lower.filter(\.isNumber))
                let byNumber = num.flatMap { $0 >= 1 && $0 <= offeredFiles.count ? offeredFiles[$0 - 1] : nil }
                let pick = byNumber ?? offeredFiles.first { lower.contains($0.deletingPathExtension().lastPathComponent.lowercased()) }
                offeredFiles = []
                if let url = pick {
                    turns.append(Turn(fromUser: false, text: "Here's \(url.lastPathComponent).", file: url))
                    return
                }
            }
            // "Send me my CV pdf": find it on the Mac; one match is sent, several are offered as choices.
            if let words = FileFinder.wanted(in: q) {
                status = "Searching your Mac…"
                let found = await Task.detached { FileFinder.search(words) }.value
                status = nil
                if found.isEmpty {
                    say("I couldn't find a file matching “\(words)”. Try another word from its name.")
                } else if found.count == 1 {
                    turns.append(Turn(fromUser: false, text: "Found it: \(found[0].lastPathComponent).", file: found[0]))
                } else {
                    offeredFiles = found
                    let list = found.enumerated().map { "\($0.offset + 1). \($0.element.lastPathComponent)" }.joined(separator: "\n")
                    say("I found a few. Which one?\n" + list, choices: found.map(\.lastPathComponent))
                }
                return
            }
            // "open my documents folder": Finder on the Mac, or a list of what's inside when you're on your phone.
            if let name = FolderOpener.wanted(in: q) {
                guard let url = FolderOpener.find(name) else {
                    say("I couldn't find a folder called “\(name)” in your home, Documents, Desktop or Downloads.")
                    return
                }
                if fromPhone || ClaudeCLI.screenLocked {
                    let items = ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? [])
                        .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
                                > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
                    let files = items.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }.prefix(8)
                    offeredFiles = Array(files)
                    say("Newest in \(url.lastPathComponent) (\(items.count) items). Tap one to get it.", choices: files.map(\.lastPathComponent))
                } else {
                    NSWorkspace.shared.open(url)
                    say("Opened \(url.lastPathComponent).")
                }
                return
            }
            // Planner commands with a clear shape ("add gym tomorrow", "focus 25 min") run instantly, no model needed.
            if let quick = QuickCommand.match(q) {
                let notes = apply(quick, store: store)
                say(notes.isEmpty ? "I couldn't do that one. Try rewording it." : notes.joined(separator: "\n"))
                return
            }
            // "Find me hotels in Nuwara Eliya under 50k LKR": a web lookup. Search first, then answer from the results.
            if CloudModel.ready, Self.isWebLookup(q) {
                status = "Searching the web…"
                let web = await WebTools.context(for: Self.searchQuery(q))
                let prompt = web.map {
                    "\(q)\n\nUse these live web results. Give 3-6 concrete options with name, price (in the currency asked) and where to book or the site, and say if a price couldn't be confirmed. Don't invent places or prices.\n\n\($0)"
                } ?? q
                if let answer = try? await CloudModel.chat(prompt) {
                    status = nil
                    turns.append(Turn(fromUser: false, text: answer, note: Self.cloudNote))
                    return
                }
                status = nil
            }
            // General questions (nothing about you, your files or your planner) get a fast answer from the free cloud model.
            if CloudModel.ready, PrivacyRouter.isGeneral(q) {
                status = "Thinking…"
                let past = turns.dropLast().filter { $0.note == Self.cloudNote || ($0.fromUser && PrivacyRouter.isGeneral($0.text)) }
                let history: [(user: Bool, text: String)] = past.suffix(6).map { (user: $0.fromUser, text: $0.text) }
                if let answer = try? await CloudModel.chat(q, history: history) {
                    status = nil
                    turns.append(Turn(fromUser: false, text: answer, note: Self.cloudNote))
                    return
                }
                status = nil   // Cloud failed: fall through to the local model.
            }
            // "Check Sam's WhatsApp…": read the chat first, then hand it to Claude or answer from it.
            var chatContext: String?
            if let wanted = WhatsAppReader.wanted(in: q, now: store.now) {
                status = "Reading WhatsApp…"
                do {
                    let chat = try await WhatsAppReader.read(wanted)
                    chatContext = "\(WhatsAppReader.marker) with \(chat.contact) (\(chat.messages.count))\n"
                        + WhatsAppReader.transcript(contact: chat.contact, chat.messages)
                    status = nil
                } catch {
                    status = nil
                    say(error.localizedDescription)
                    return
                }
            }
            if Self.wantsClaude(q) {
                await routeToClaude(q + (chatContext ?? ""), routeBy: q, store: store)
                return
            }
            // Something you've asked before in the same words: replay what the AI worked out last time, no model needed.
            if let replay = LearnedShortcuts.actions(for: q, now: store.now) {
                let notes = apply(replay, store: store)
                if !notes.isEmpty {
                    turns.append(Turn(fromUser: false, text: notes.joined(separator: "\n"), note: LearnedShortcuts.note))
                    return
                }
            }
            do {
                // Step 1: a strict, low-temperature pass that only decides planner changes.
                // Small models are far more reliable doing this on its own than mixed into a chatty reply.
                let rawActions = try await using { try await model.chat([.init(role: "user", content: actionPrompt(store: store, message: q))],
                                                      temperature: 0, maxTokens: 150) }
                let parsed = AssistantAction.parse(rawActions).actions
                // Bigger jobs go to the Claude app with the whole message, so nothing is lost in Gemma's summary.
                if parsed.contains(where: { if case .claude = $0 { true } else { false } }) {
                    await routeToClaude(q, store: store)
                    return
                }
                var notes = apply(parsed, store: store)
                if !notes.isEmpty { LearnedShortcuts.save(message: q, actions: parsed) }
                if parsed.contains(.claudePlan) { notes += await importClaudePlan(store: store) }
                // Web lookups: the results go into the reply prompt so the answer is grounded in them.
                var web: [String] = chatContext.map { [$0 + "\n(Answer from this chat; quote it rather than guessing.)"] } ?? []
                for case .search(let query) in parsed.prefix(2) {
                    status = "Searching the web…"
                    if let c = await WebTools.context(for: query) { web.append(c); notes.append("Searched “\(query)”") }
                }
                for case .find(let query) in parsed.prefix(1) {
                    status = "Searching your Mac…"
                    let files = await WebTools.findFiles(query)
                    web.append(files.isEmpty ? "Files on the Mac matching \"\(query)\": none found."
                               : "Files on the Mac matching \"\(query)\":\n" + files.map { "- " + $0.path(percentEncoded: false).replacingOccurrences(of: WebTools.home, with: "~") }.joined(separator: "\n"))
                    notes.append("Searched your Mac for “\(query)” (\(files.count) found)")
                }
                status = nil
                // Step 2: the reply, told exactly what the app changed so it never claims otherwise.
                let memories = await recall(q, limit: 10)
                await CalendarBridge.refresh(from: store.now)
                let think = BuddySmarts.needsThinking(q)
                if think { status = "Thinking it through…" }
                var messages = [LocalModel.Message(role: "system", content: systemPrompt(store: store, memories: memories))]
                // Failed answers aren't conversation; sending them back only confuses the model.
                let history = turns.filter { $0.note != Self.failedNote && !$0.text.hasPrefix("LM Studio error") }
                for t in history.suffix(7) { messages.append(.init(role: t.fromUser ? "user" : "assistant", content: t.text)) }
                // Gemma's chat template has no system role; fold it into the first user turn.
                messages = Self.foldSystem(messages)
                // What the app actually changed goes right next to the question, where a small model won't miss it.
                messages[messages.count - 1].content += notes.isEmpty
                    ? "\n\n(App note: no planner changes were made for this message. Do not say you added, removed, moved or ticked anything.)"
                    : "\n\n(App note: the app made exactly these changes: " + notes.joined(separator: "; ") + ". Confirm them briefly; claim nothing else.)"
                if !web.isEmpty {
                    messages[messages.count - 1].content += "\n\n" + web.joined(separator: "\n\n")
                        + "\n(Answer from these results; for web results say briefly which site it came from. If they don't answer it, say so.)"
                }
                let tomorrow = TimeZoneConfig.calendar.date(byAdding: .day, value: 1, to: store.now)!
                messages[messages.count - 1].content += "\n(Today is \(Self.dayName(store.now)); tomorrow is \(Self.dayName(tomorrow)).)"
                let raw = try await using { try await model.chat(messages, maxTokens: think ? 900 : 500, think: think) }
                status = nil
                var text = AssistantAction.parse(raw).text
                // Gemma didn't get it: hand the whole request to Claude, which copes with vague or many-step asks.
                if notes.isEmpty, web.isEmpty, Self.soundsLost(text), ClaudeCLI.binary != nil {
                    let t = await sendToClaudeInBackground(q, store: store)
                    if !t.isEmpty { turns.append(Turn(fromUser: false, text: t, note: "Handed to Claude")) }
                    return
                }
                if notes.isEmpty, Self.claimsChange(text) {
                    text = "I couldn't make that change, so nothing was added or removed. Try e.g. “add Practice the piano daily until 7 December”, “remove Gym on Saturday” or “remove Combined maths revision every week”."
                }
                turns.append(Turn(fromUser: false, text: text.isEmpty ? "Done." : text, note: notes.isEmpty ? nil : notes.joined(separator: " · ")))
                if store.theme.assistantLearns { await learn(from: q, answer: text) }
            } catch {
                // Local model is off or broke: Claude can still do it.
                if ClaudeCLI.binary != nil {
                    let t = await sendToClaudeInBackground(q, store: store)
                    if !t.isEmpty { turns.append(Turn(fromUser: false, text: t, note: "Handed to Claude")) }
                    return
                }
                turns.append(Turn(fromUser: false, text: error.localizedDescription, note: Self.failedNote))
                status = "offline"
            }
        }
    }

    /// "I'm not sure what you mean", "could you clarify": the local model didn't understand.
    nonisolated static func soundsLost(_ text: String) -> Bool {
        let t = text.lowercased()
        if t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return [#"\b(i'?m|i am) not (sure|certain) (what|which|how)"#, #"\b(could|can) you (clarify|rephrase|explain|be more specific)"#,
                #"\bi (don'?t|do not|didn'?t) (understand|know what you)"#, #"\bnot sure i (follow|understand)"#,
                #"\bi can'?t (do|access|open|help with) that"#, #"\bi'?m unable to"#, #"\bwhat do you mean"#]
            .contains { t.range(of: $0, options: .regularExpression) != nil }
    }

    /// True when a reply says it changed the planner ("I've removed…", "I added…").
    nonisolated static func claimsChange(_ text: String) -> Bool {
        let patterns = [
            // "I've added", "I removed"
            #"\bI(?:'ve| have)?\s+(?:\w+\s+)?(?:added|removed|deleted|ticked|marked|moved|scheduled|cleared|cancelled|canceled|updated|put)\b"#,
            // "I'll add", "I will make sure", "I'm going to schedule"
            #"\bI(?:'ll| will|'m going to| am going to)\s+(?:\w+\s+)?(?:add|remove|delete|tick|mark|move|schedule|ensure|make sure|put|set|plan|update)\b"#,
            // "is scheduled", "has been added", "are now on your planner"
            #"\b(?:is|are|has been|have been)\s+(?:now\s+)?(?:scheduled|added|removed|on your (?:planner|list))\b"#,
        ]
        return patterns.contains { text.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    /// "Sunday 1 November".
    nonisolated static func dayName(_ d: Date) -> String {
        d.formatted(Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).weekday(.wide).day().month(.wide))
    }

    static func foldSystem(_ m: [LocalModel.Message]) -> [LocalModel.Message] {
        guard let first = m.first, first.role == "system", m.count > 1, m[1].role == "user" else { return m }
        var rest = Array(m.dropFirst())
        rest[0].content = first.content + "\n\n---\n\n" + rest[0].content
        return rest
    }

    private func systemPrompt(store: ScheduleStore, memories: [BrainVault.Memory]) -> String {
        let now = store.now
        let tz = TimeZoneConfig.timeZone
        let fmt = Date.FormatStyle(timeZone: tz)
        let today = PlannerDay.key(now)
        let cal = TimeZoneConfig.calendar
        func time(_ d: Date) -> String { d.formatted(fmt.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) }

        var s = """
        You are the user's personal assistant inside their Buddy app on their Mac. Be brief, warm and practical: \
        2–4 sentences unless asked for more. Use what you know about them below; never invent facts about them.
        Now: \(now.formatted(fmt.weekday(.wide).day().month(.wide).hour().minute())) (local time).
        Today is \(Self.dayName(now)) and tomorrow is \(Self.dayName(cal.date(byAdding: .day, value: 1, to: now)!)). \
        Use the dates and day names exactly as listed below; never work out a date yourself.
        """

        if let about = vault.read("About me").map(BrainVault.facts(in:)), !about.isEmpty {
            s += "\n\n## About them\n" + about.suffix(15).map { "- " + $0 }.joined(separator: "\n")
        }
        if let prefs = vault.read("Preferences").map(BrainVault.facts(in:)), !prefs.isEmpty {
            s += "\n\n## How they like things\n" + prefs.suffix(8).map { "- " + $0 }.joined(separator: "\n")
        }
        let corrections = BrainVault.facts(in: vault.read("Corrections") ?? "").suffix(5)
        if !corrections.isEmpty {
            s += "\n\n## Things you misread before\n" + corrections.map { "- " + $0 }.joined(separator: "\n")
        }
        let other = memories.filter { !["About me", "Preferences", "Corrections"].contains($0.note) }
        if !other.isEmpty {
            s += "\n\n## Relevant memories\n" + other.map { "- [\($0.note)] \($0.text)" }.joined(separator: "\n")
        }

        // Each of the next seven days, labelled with its real weekday and date, so the model never has to calculate one.
        for i in 0..<7 {
            let day = cal.date(byAdding: .day, value: i, to: now)!
            let label = i == 0 ? "Today, " : i == 1 ? "Tomorrow, " : ""
            var lines: [String] = []
            if i < 2 {
                lines += ScheduleEngine.occurrences(on: day, in: store.schedule).filter { !$0.block.isAllDay }
                    .map { "- \(time($0.start))–\(time($0.end)) \($0.block.title) (timetable)" }
            }
            lines += CalendarBridge.byDay[PlannerDay.key(day)] ?? []
            lines += store.tasks(on: day).map { "- [\($0.done ? "x" : " ")] \($0.title)" }
            s += "\n\n## \(label)\(Self.dayName(day))\n" + (lines.isEmpty ? "- nothing planned" : lines.joined(separator: "\n"))
        }
        if let p = store.papers.promptSummary { s += "\n\n## Past paper scores\n" + p }
        if let f = FocusLog.summary(day: today) { s += "\n\nFocused today: \(f)." }
        if store.focus.isActive, let t = store.focus.title { s += "\nFocus timer running: \(t), \(TimeFormat.remaining(store.focus.remaining())) left." }
        let screen = store.screenTime.todaySeconds
        if screen > 0 { s += "\n\nScreen time today: \(TimeFormat.hm(screen)) (limit \(TimeFormat.hm(Double(store.theme.screenLimitMinutes) * 60)))." }
        let w = store.weeklySummary(containing: now)
        if let p = w.progress { s += " This week: \(w.done)/\(w.total) tasks done (\(Int(p * 100))%)." }
        let bdays = store.schedule.birthdays.compactMap { BirthdayEngine.next($0, from: now) }.sorted { $0.date < $1.date }.prefix(3)
        if !bdays.isEmpty {
            s += "\nUpcoming birthdays: " + bdays.map { "\($0.birthday.name) \($0.date.formatted(fmt.day().month(.abbreviated)))" }.joined(separator: ", ") + "."
        }
        if let j = vault.recentJournals(2).first(where: { $0.0 != today }) {
            s += "\n\n## Yesterday's journal\n" + String(j.1.prefix(600))
        }
        return s
    }

    private func actionPrompt(store: ScheduleStore, message: String) -> String {
        let now = store.now
        let fmt = Date.FormatStyle(timeZone: TimeZoneConfig.timeZone)
        let open = (0..<7).flatMap { i -> [String] in
            let d = TimeZoneConfig.calendar.date(byAdding: .day, value: i, to: now)!
            return store.tasks(on: d).filter { !$0.done }.map(\.title)
        }
        let list = Array(NSOrderedSet(array: open)).compactMap { $0 as? String }.prefix(25)
        let previous = turns.dropLast().last(where: { !$0.fromUser })?.text
        let repeating = Array(NSOrderedSet(array: store.schedule.taskTemplate.map(\.title))).compactMap { $0 as? String }
        let corrections = BrainVault.facts(in: vault.read("Corrections") ?? "").suffix(8).map { "- " + $0 }.joined(separator: "\n")
        return """
        You turn a message into planner commands. Output only command lines, nothing else.
        add | day | title (day is today, tomorrow, or a weekday name like sunday; keep any time they gave, e.g. "Revise chemistry 7pm")
        add | daily until yyyy-MM-dd | title (every day up to that date; leave out "until" if no end was given)
        add | every monday and thursday until yyyy-MM-dd | title (only on the weekdays they named)
        If they say "it" or "that", use the task from your previous reply as the title.
        remove | day | exact title from the task list (delete it on that one day)
        remove | every week | exact title from the repeating list (stop it repeating in all weeks)
        done | exact title from the task list
        forget | the fact to forget
        search | web search query (for news, weather, facts, prices, how-tos, anything outside the planner or that you don't know)
        open | app name, website, or a file path from the found files (e.g. "open | spotify", "open | youtube.com")
        find | file name or words to look for on their Mac (when they ask to find a file, document, photo or folder)
        focus | minutes | what to focus on (when they want to focus, study or work on something for a set time; default 25)
        stopfocus (when they want to stop or end the focus timer)
        score | subject | paper name | score like 68% or 34/50 | weak: topic, topic (when they report a past paper or test result)
        claudeplan (when they ask to add or import Claude's plan, schedule or answer as tasks)
        claude | their request (when they ask you to make, write or draft a document, report, essay, presentation, plan or code; Claude does those)
        Use add only if they ask to add, schedule, plan or be reminded of something. Use remove if they ask to remove, \
        delete, cancel or drop a task; use "every week" when they say all weeks, every week or always. Use done only if \
        they say they finished or already did a listed task. Use forget only if they ask you to forget something.
        They may name a task loosely ("maths lesson"): pick the closest exact title from the lists.
        Use search when they ask about something in the outside world (weather, news, facts, places, prices). Never search for their own tasks, day, schedule, plans or habits: the app already knows those. Use open when they ask to open, launch or go to an app or site.
        If the message needs no change and no lookup (chat, advice, or a question about their planner), output NONE.

        Today is \(now.formatted(fmt.weekday(.wide))) \(PlannerDay.key(now)).
        Unfinished tasks: \(list.isEmpty ? "none" : list.joined(separator: "; "))
        Repeating every week: \(repeating.isEmpty ? "none" : repeating.joined(separator: "; "))

        \(corrections.isEmpty ? "" : "Past mistakes to avoid (how this user's messages should be read):\n" + corrections + "\n")
        \(previous.map { "Your previous reply (for context): " + $0.prefix(300) + "\n" } ?? "")
        Message: \(message)
        """
    }

    /// Carries out ACTION lines and returns short labels for what happened.
    private func apply(_ actions: [AssistantAction], store: ScheduleStore) -> [String] {
        actions.compactMap { a -> String? in
            switch a {
            case .add(let day, let title):
                guard let d = AssistantAction.resolveDay(day, now: store.now) else { return nil }
                // Small models sometimes "add" a task that's already there; skip those.
                let bare = QuickEntryParser.splitTaskTime(title).0
                if store.tasks(on: d).contains(where: { $0.title.caseInsensitiveCompare(bare) == .orderedSame }) { return nil }
                store.addTask(title, on: d)
                return "Added “\(title)”"
            case .addRepeat(let weekdays, let until, let title):
                let cal = TimeZoneConfig.calendar
                let bare = QuickEntryParser.splitTaskTime(title).0
                var d = cal.startOfDay(for: store.now), added = 0
                while d <= until {
                    if weekdays?.contains(cal.component(.weekday, from: d)) ?? true,
                       !store.tasks(on: d).contains(where: { $0.title.caseInsensitiveCompare(bare) == .orderedSame }) {
                        store.addTask(title, on: d)
                        added += 1
                    }
                    d = cal.date(byAdding: .day, value: 1, to: d)!
                }
                guard added > 0 else { return nil }
                return "Added “\(title)” to \(added) day\(added == 1 ? "" : "s") until \(until.formatted(Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).day().month(.abbreviated)))"
            case .remove(let day, let title):
                guard let d = AssistantAction.resolveDay(day, now: store.now) else { return nil }
                let ts = store.tasks(on: d)
                guard let t = ts.first(where: { $0.title.caseInsensitiveCompare(title) == .orderedSame })
                        ?? ts.first(where: { $0.title.localizedCaseInsensitiveContains(title) }) else { return nil }
                store.deleteTasks(ids: [t.id])
                return "Removed “\(t.title)” on \(d.formatted(Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).weekday(.wide)))"
            case .removeEvery(let title):
                guard let n = store.removeRepeating(title: title) else { return nil }
                return "Stopped “\(title)” repeating (removed \(n) upcoming)"
            case .done(let title):
                let open = store.schedule.tasks.filter { !$0.done }
                guard let t = open.first(where: { $0.title.caseInsensitiveCompare(title) == .orderedSame })
                        ?? open.first(where: { $0.title.localizedCaseInsensitiveContains(title) }) else { return nil }
                store.setTaskDone(id: t.id)
                return "Ticked “\(t.title)”"
            case .search, .find, .claude, .claudePlan:
                return nil
            case .shortcut(let name): return ComputerControl.runShortcut(name)
            case .volume(let change): return ComputerControl.volume(change)
            case .media(let command): return ComputerControl.media(command)
            case .remind(let when, let what):
                guard let date = ReminderTime.parse(when, now: store.now) else { return nil }
                Task { _ = await RemindersBridge.remind(what, at: date) }
                return "Reminder: “\(what)” at \(date.formatted(Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).weekday(.abbreviated).hour().minute()))"
            case .focus(let minutes, let title):
                store.focus.start(title: title, minutes: minutes)
                return "Focusing on “\(title)” for \(minutes) min"
            case .stopFocus:
                guard store.focus.isActive else { return nil }
                let m = store.focus.stop()
                return "Stopped focus after \(m) min"
            case .score(let subject, let paper, let score, let weak):
                guard let pct = PaperScore.parsePercent(score) else { return nil }
                store.papers.add(PaperScore(day: PlannerDay.key(store.now), subject: subject.capitalized, paper: paper, percent: pct, weakTopics: weak))
                return "Logged \(subject.capitalized) \(paper): \(Int(pct))%" + (weak.isEmpty ? "" : " (weak: \(weak.joined(separator: ", ")))")
            case .open(let target):
                guard let opened = WebTools.open(target) else { return nil }
                return "Opened \(opened)"
            case .forget(let fact):
                let n = vault.forget(fact)
                return n > 0 ? "Forgot \(n) note\(n == 1 ? "" : "s")" : nil
            }
        }
    }

    // MARK: Learning

    /// After a chat: ask the model which durable facts about the user it revealed, and file them.
    private func learn(from question: String, answer: String) async {
        let prompt = """
        Read this message from the user and list any lasting facts it reveals about them: preferences, goals, habits, \
        routines, studies, health, plans, or people in their life (names, relationships, birthdays). Ignore one-off \
        requests, small talk, and requests to add, remove or change tasks — the planner already records those. Write each fact as a short third-person sentence.
        Output one per line exactly as: Topic :: fact
        Topics: About me, Preferences, Goals, Habits, Studies, Health, Routines, or "Person: Name".
        If there is nothing worth remembering, output NONE.

        User: \(question)
        """
        guard let raw = try? await using({ try await model.chat([.init(role: "user", content: prompt)], temperature: 0.1, maxTokens: 200) }) else { return }
        let day = PlannerDay.key(store?.now ?? Date())
        var learned: [String] = []
        for (topic, fact) in MemoryExtraction.parse(raw).prefix(5) {
            let note = BrainVault.noteName(forTopic: topic)
            if vault.remember(fact, in: note, on: day) {
                learned.append(fact)
                vault.logChat("Learned: \(fact) → [[\(note)]]", dayKey: day)
            }
        }
        vault.logChat("Asked: \(question.prefix(140))", dayKey: day)
        vault.logChat("Buddy: \(answer.prefix(160))", dayKey: day)
        lastLearned = learned
        if !learned.isEmpty { await refreshIndex() }
    }

    // MARK: Recall

    /// The facts most related to the query: embedding search when LM Studio has an embedding model, else keywords.
    private func recall(_ query: String, limit: Int) async -> [BrainVault.Memory] {
        let all = vault.memories()
        guard !all.isEmpty else { return [] }
        await refreshIndex()
        if let q = await model.embed([query])?.first {
            let scored = all.compactMap { m in index[key(m)].map { (m, cosine(q, $0)) } }
            if !scored.isEmpty {
                return scored.filter { $0.1 > 0.35 }.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
            }
        }
        return vault.keywordSearch(query, limit: limit)
    }

    private func key(_ m: BrainVault.Memory) -> String { m.note + "|" + m.text }
    private var indexURL: URL { vaultURL.appendingPathComponent(".timetable-index.json") }

    private func loadIndex() {
        if let d = try? Data(contentsOf: indexURL), let i = try? JSONDecoder().decode([String: [Double]].self, from: d) { index = i }
    }

    /// Embeds any facts not yet indexed (including ones the user added in Obsidian) and drops deleted ones.
    private func refreshIndex() async {
        let all = vault.memories()
        let keys = Set(all.map(key))
        let missing = all.filter { index[key($0)] == nil }
        var changed = index.keys.contains { !keys.contains($0) }
        index = index.filter { keys.contains($0.key) }
        if !missing.isEmpty, let vecs = await model.embed(missing.map { "\($0.note): \($0.text)" }), vecs.count == missing.count {
            for (m, v) in zip(missing, vecs) { index[key(m)] = v }
            changed = true
        }
        if changed, let d = try? JSONEncoder().encode(index) { try? d.write(to: indexURL, options: .atomic) }
    }

    // MARK: Journal & weekly reflection

    /// Writes journal entries for recent finished days that don't have one, then reflects if a week has passed.
    func catchUpJournal() {
        guard let store else { return }
        let cal = TimeZoneConfig.calendar
        for back in (1...7).reversed() {
            guard let d = cal.date(byAdding: .day, value: -back, to: store.now) else { continue }
            let k = PlannerDay.key(d)
            let tasks = store.tasks(on: d)
            let screen = store.screenTime.log.seconds(on: d)
            if tasks.isEmpty && screen == 0 { continue }
            writeJournal(for: d, overwriteDay: !vault.hasJournal(k) || !(vault.read(vault.journalNote(k)) ?? "").contains("## Day"))
        }
        Task { await reflectIfDue() }
    }

    /// The day in numbers: tasks done and missed, screen time and top apps. Keeps any chat notes.
    func writeJournal(for d: Date, overwriteDay: Bool = true) {
        guard let store, overwriteDay else { return }
        let k = PlannerDay.key(d)
        let tasks = store.tasks(on: d)
        let done = tasks.filter(\.done), missed = tasks.filter { !$0.done }
        let fmt = Date.FormatStyle(timeZone: TimeZoneConfig.timeZone)
        var s = "# \(d.formatted(fmt.weekday(.wide).day().month(.wide).year()))\n\n## Day\n"
        s += "- Tasks: \(done.count) of \(tasks.count) done\n"
        if !done.isEmpty { s += "- Done: " + done.map(\.title).joined(separator: ", ") + "\n" }
        if !missed.isEmpty { s += "- Missed: " + missed.map(\.title).joined(separator: ", ") + "\n" }
        let secs = store.screenTime.log.seconds(on: d)
        if secs > 0 {
            let level = ScreenTimeLevel(seconds: secs, limitMinutes: store.theme.screenLimitMinutes)
            s += "- Screen time: \(TimeFormat.hm(secs)) (\(level.label.lowercased()))\n"
            let apps = store.screenTime.topApps(on: d, limit: 3)
            if !apps.isEmpty { s += "- Top apps: " + apps.map { "\($0.0) \(TimeFormat.hm($0.1))" }.joined(separator: ", ") + "\n" }
        }
        s += "\nSee [[Home]] · [[Habits]]\n"
        if let old = vault.read(vault.journalNote(k)), let r = old.range(of: "## Chat notes") {
            s += "\n" + old[r.lowerBound...]
        }
        vault.write(vault.journalNote(k), s)
    }

    /// Once a week: read the last 7 journals and write the patterns it sees into Habits.
    func reflectIfDue() async {
        guard !reflecting, let store, store.theme.assistantOn, Self.idleSeconds >= 180 || digesting else { return }
        let last = UserDefaults.standard.object(forKey: Self.reflectedKey) as? Date ?? .distantPast
        let journals = vault.recentJournals(7).filter { $0.1.contains("## Day") }
        guard store.now.timeIntervalSince(last) > 6.5 * 86400, journals.count >= 3 else { return }
        reflecting = true
        defer { reflecting = false }
        let known = BrainVault.facts(in: vault.read("Habits") ?? "")
        let prompt = """
        These are the user's daily journal notes from the past week. List up to 4 useful patterns about their habits \
        (e.g. which tasks they skip, which days go well, screen-time trends). Short third-person sentences, one per line, \
        starting with "- ". Skip anything already known. If nothing stands out, output NONE.

        Already known:
        \(known.suffix(12).map { "- " + $0 }.joined(separator: "\n"))

        Journal:
        \(journals.reversed().map { String($0.1.prefix(500)) }.joined(separator: "\n\n"))
        """
        guard let raw = try? await using({ try await model.chat([.init(role: "user", content: prompt)], temperature: 0.2, maxTokens: 250) }) else { return }
        let day = PlannerDay.key(store.now)
        for line in raw.components(separatedBy: "\n") where line.trimmingCharacters(in: .whitespaces).hasPrefix("- ") {
            vault.remember(String(line.trimmingCharacters(in: .whitespaces).dropFirst(2)), in: "Habits", on: day)
        }
        await writeWeeklySummary(journals: journals)
        UserDefaults.standard.set(store.now, forKey: Self.reflectedKey)
        await refreshIndex()
    }

    // MARK: Get to know you

    private func answerOnboarding(_ answer: String, step: Int) async {
        let qs = BuddySmarts.onboarding
        if BuddySmarts.isStop(answer) {
            onboardingStep = nil
            say("No problem, I've saved what you told me. Say “get to know me” any time to go again.")
            return
        }
        if !BuddySmarts.isSkip(answer), let store {
            let q = qs[step]
            let fact = "\(q.label): \(answer.trimmingCharacters(in: .whitespacesAndNewlines))"
            if vault.remember(fact, in: q.topic, on: PlannerDay.key(store.now)) {
                lastLearned = [fact]
                vault.logChat("Learned: \(fact) → [[\(q.topic)]]", dayKey: PlannerDay.key(store.now))
            }
        }
        let next = step + 1
        if next < qs.count {
            onboardingStep = next
            say(qs[next].text)
        } else {
            onboardingStep = nil
            vault.rebuildHome()
            await refreshIndex()
            say("Thanks! That's all saved in my memory. I'll use it from now on.")
        }
    }

    // MARK: Nightly digest

    /// Once per finished day: re-reads that day's journal and chats, files every lasting fact into the right note,
    /// and writes a "What I learned" section into the day's journal. Runs within a minute of the day ending
    /// (or when the app next opens), and once a week also writes the weekly summary.
    func digestIfDue() async {
        guard !digesting, let store, store.theme.assistantOn, store.theme.assistantLearns, backgroundAllowed() else { return }
        let cal = TimeZoneConfig.calendar
        var done = Set(UserDefaults.standard.stringArray(forKey: Self.digestedKey) ?? [])
        let pending = (1...3).reversed().compactMap { cal.date(byAdding: .day, value: -$0, to: store.now) }
            .filter { !done.contains(PlannerDay.key($0)) }
        guard !pending.isEmpty else { return }
        digesting = true
        let wasAsleep = modelState != .ready
        defer { digesting = false; Task { await unloadAfterBackground(wasAsleep: wasAsleep) } }
        for d in pending {
            let k = PlannerDay.key(d)
            if !(vault.read(vault.journalNote(k)) ?? "").contains("## Day") { writeJournal(for: d) }
            if let journal = vault.read(vault.journalNote(k)), !journal.contains("## What I learned") {
                // If LM Studio isn't running, try again later instead of skipping the day.
                guard await digest(day: k, journal: journal) else { break }
            }
            done.insert(k)
        }
        UserDefaults.standard.set(Array(done.sorted().suffix(30)), forKey: Self.digestedKey)
        await reflectIfDue()
    }

    @discardableResult
    private func digest(day: String, journal: String) async -> Bool {
        let known = vault.memories().suffix(40).map { "- [\($0.note)] \($0.text)" }.joined(separator: "\n")
        let prompt = """
        This is one day of the user's journal: what they planned and did, and what they talked about with you. \
        List every lasting thing it shows about them: habits, preferences, goals, studies, health, routines, people. \
        Include patterns (e.g. skipped a task again, studied late, used an app a lot). Skip anything already known. \
        Write each as a short third-person sentence.
        Output one per line exactly as: Topic :: fact
        Topics: About me, Preferences, Goals, Habits, Studies, Health, Routines, or "Person: Name".
        If nothing new, output NONE.

        Already known:
        \(known)

        Journal for \(day):
        \(journal.prefix(3000))
        """
        guard let raw = try? await using({ try await model.chat([.init(role: "user", content: prompt)], temperature: 0.1, maxTokens: 400) }) else { return false }
        var learned: [String] = []
        for (topic, fact) in MemoryExtraction.parse(raw).prefix(10) {
            let note = BrainVault.noteName(forTopic: topic)
            if vault.remember(fact, in: note, on: day) { learned.append("- \(fact) → [[\(note)]]") }
        }
        // Also list what was picked up live during the day's chats.
        let live = journal.components(separatedBy: "\n").filter { $0.hasPrefix("- Learned: ") }.map { "- " + $0.dropFirst(11) }
        let all = live + learned
        var text = vault.read(vault.journalNote(day)) ?? journal
        text += (text.hasSuffix("\n") ? "" : "\n") + "\n## What I learned\n" + (all.isEmpty ? "- Nothing new.\n" : all.joined(separator: "\n") + "\n")
        vault.write(vault.journalNote(day), text)
        vault.rebuildHome()
        if !learned.isEmpty { await refreshIndex() }
        return true
    }

    // MARK: Studying the Mac

    /// After the set time each evening (or on the next launch if the Mac was off), learn from the day's Mac activity.
    func studyIfDue() async {
        guard let store, store.theme.assistantOn, store.theme.macStudyOn, backgroundAllowed() else { return }
        // A failed try waits 30 minutes before the next, instead of reloading the model every minute.
        if let t = lastStudyTry, Date().timeIntervalSince(t) < 1800 { return }
        let cal = TimeZoneConfig.calendar
        let minute = cal.component(.hour, from: store.now) * 60 + cal.component(.minute, from: store.now)
        let today = PlannerDay.key(store.now)
        let last = UserDefaults.standard.string(forKey: Self.studiedKey) ?? ""
        // Today once the time has passed; otherwise yesterday if it was missed.
        let day: Date
        if minute >= store.theme.macStudyMinute { day = store.now }
        else { day = cal.date(byAdding: .day, value: -1, to: store.now)! }
        let key = PlannerDay.key(day)
        guard key > last, key <= today else { return }
        lastStudyTry = Date()
        let wasAsleep = modelState != .ready
        _ = await studyMac(day: day)
        await unloadAfterBackground(wasAsleep: wasAsleep)
    }

    /// Looks over one day on the Mac and files what it learns. Returns a one-line result for the chat.
    @discardableResult
    func studyMac(day: Date) async -> String {
        guard !studying, let store else { return "Already studying, give me a moment." }
        studying = true
        defer { studying = false }
        let key = PlannerDay.key(day)
        let snap = await MacStudy.gather(day: day, apps: store.screenTime.topApps(on: day, limit: 12),
                                         hours: store.screenTime.hours(on: day), activeSeconds: store.screenTime.log.seconds(on: day))
        guard !snap.isEmpty else {
            UserDefaults.standard.set(key, forKey: Self.studiedKey)
            return "Nothing to learn from yet today."
        }
        writeJournal(for: day)
        let journal = vault.read(vault.journalNote(key)) ?? ""
        let known = vault.memories().suffix(60).map { "- [\($0.note)] \($0.text)" }.joined(separator: "\n")
        let prompt = MacStudy.prompt(day: key, snapshot: snap, journal: journal, known: known)
        // Local model only: this is private.
        guard let raw = try? await using({ try await model.chat([.init(role: "user", content: prompt)], temperature: 0.1, maxTokens: 500) }) else {
            return "I couldn't reach the local model, so I'll try again later."
        }
        var learned: [String] = []
        for (topic, fact) in MemoryExtraction.parse(raw).prefix(12) {
            let note = BrainVault.noteName(forTopic: topic)
            if vault.remember(fact, in: note, on: key) { learned.append("- \(fact) → [[\(note)]]") }
        }
        var note = "# Mac on \(key)\n\n" + snap.text + "\n\n## What I learned\n"
        note += learned.isEmpty ? "- Nothing new.\n" : learned.joined(separator: "\n") + "\n"
        note += "\nSee [[Journal/\(key)]] · [[Home]]\n"
        vault.write("Mac/" + key, note)
        vault.rebuildHome()
        if !learned.isEmpty { await refreshIndex() }
        UserDefaults.standard.set(key, forKey: Self.studiedKey)
        lastLearned = learned.map { String($0.dropFirst(2)) }
        return learned.isEmpty ? "I looked over today on your Mac. Nothing new to learn."
            : "I looked over today on your Mac and learned \(learned.count) thing\(learned.count == 1 ? "" : "s"):\n" + learned.joined(separator: "\n")
    }

    // MARK: Weekly summary

    /// "Weekly/2026-10-26": the week's numbers plus Buddy's short read on how it went.
    private func writeWeeklySummary(journals: [(String, String)]) async {
        guard let store else { return }
        let cal = TimeZoneConfig.calendar
        let end = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: store.now))!
        let start = cal.date(byAdding: .day, value: -6, to: end)!
        let keys = (0..<7).map { PlannerDay.key(cal.date(byAdding: .day, value: $0, to: start)!) }
        let tasks = keys.flatMap { k in store.tasks(on: PlannerDay.date(k)!) }
        let doneCount = tasks.filter(\.done).count
        let missed = Dictionary(tasks.filter { !$0.done }.map { ($0.title, 1) }, uniquingKeysWith: +).sorted { $0.value > $1.value }.prefix(3)
        let focus = FocusLog.all().filter { keys.contains($0.day) }.reduce(0) { $0 + $1.minutes }
        let screen = keys.reduce(0.0) { $0 + store.screenTime.log.seconds(on: PlannerDay.date($1)!) }
        let scores = store.papers.scores.filter { keys.contains($0.day) }

        var stats = "- Tasks: \(doneCount) of \(tasks.count) done\n- Focus: \(focus / 60)h \(focus % 60)m\n"
        if screen > 0 { stats += "- Screen time: \(TimeFormat.hm(screen)) (about \(TimeFormat.hm(screen / 7)) a day)\n" }
        if !missed.isEmpty { stats += "- Most missed: " + missed.map { "\($0.key) (\($0.value)×)" }.joined(separator: ", ") + "\n" }
        if !scores.isEmpty { stats += "- Papers: " + scores.map { "\($0.subject) \($0.paper) \(Int($0.percent))%" }.joined(separator: ", ") + "\n" }

        let prompt = """
        Write a short weekly review for the user from these numbers and journal notes: 3–5 sentences, second person, \
        honest and encouraging. Say what went well, what slipped, and one concrete thing to try next week. No headings.

        \(stats)
        \(journals.reversed().map { String($0.1.prefix(400)) }.joined(separator: "\n\n"))
        """
        let review = (try? await using({ try await model.chat([.init(role: "user", content: prompt)], temperature: 0.4, maxTokens: 300) })) ?? ""
        let fmt = Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).day().month(.abbreviated)
        var s = "# Week of \(start.formatted(fmt)) – \(end.formatted(fmt))\n\n## Numbers\n" + stats
        if !review.isEmpty { s += "\n## Review\n" + review + "\n" }
        s += "\n## Days\n" + keys.map { "- [[Journal/\($0)]]" }.joined(separator: "\n") + "\n\nSee [[Home]] · [[Habits]]\n"
        vault.write("Weekly/" + keys[0], s)
        vault.rebuildHome()
    }

    /// Checks LM Studio and reports which model would answer.
    func checkConnection() async -> String {
        if CloudModel.runsEverything {
            do {
                _ = try await CloudModel.chat(messages: [.init(role: "user", content: "Reply with just OK.")], temperature: 0, maxTokens: 5)
                return "Connected · Groq (\(CloudModel.models[0])) does all the thinking · no local model needed"
            } catch { return error.localizedDescription }
        }
        do {
            let ids = try await local.listModels()
            let chat = ids.filter { !LocalModel.isEmbedding($0) }
            let embed = ids.contains(where: LocalModel.isEmbedding)
            guard !chat.isEmpty else { return "Connected, but no chat model is loaded." }
            let m = try await local.chatModelKey()
            return "Connected · \(m.key)" + (m.loaded_instances.isEmpty ? " (asleep)" : "") + (embed ? " · smart search on" : " · keyword search (load an embedding model for better recall)")
        } catch {
            return error.localizedDescription
        }
    }
}
