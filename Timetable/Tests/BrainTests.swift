import XCTest
@testable import Timetable

final class BrainTests: XCTestCase {
    private func tempVault() -> BrainVault {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("brain-\(UUID().uuidString)")
        let v = BrainVault(root: u)
        v.prepare()
        return v
    }

    func testRememberAddsBulletAndSkipsNearDuplicates() {
        let v = tempVault()
        XCTAssertTrue(v.remember("Prefers studying in the morning", in: "Preferences", on: "2026-10-30"))
        XCTAssertFalse(v.remember("prefers studying in the morning.", in: "Preferences", on: "2026-10-31"))
        XCTAssertEqual(BrainVault.facts(in: v.read("Preferences")!), ["Prefers studying in the morning"])
        XCTAssertTrue(v.read("Home")!.contains("[[Preferences]]"))
    }

    func testForgetRemovesMatchingLines() {
        let v = tempVault()
        v.remember("Hates early lectures", in: "Preferences", on: "2026-10-30")
        v.remember("Plays football on Saturdays", in: "Habits", on: "2026-10-30")
        XCTAssertEqual(v.forget("hates early lectures"), 1)
        XCTAssertEqual(v.memories().map(\.text), ["Plays football on Saturdays"])
    }

    func testTopicMapping() {
        XCTAssertEqual(BrainVault.noteName(forTopic: "Person: amaya perera"), "People/Amaya Perera")
        XCTAssertEqual(BrainVault.noteName(forTopic: "preferences"), "Preferences")
        XCTAssertEqual(BrainVault.noteName(forTopic: "Goal"), "Goals")
        XCTAssertEqual(BrainVault.noteName(forTopic: "user"), "About me")
    }

    func testMemoryExtractionParsing() {
        let r = MemoryExtraction.parse("Here you go:\n- Preferences :: Likes coffee after lunch\nPerson: Kavi :: Kavi is their brother\nNONE")
        XCTAssertEqual(r.map(\.topic), ["Preferences", "Person: Kavi"])
        XCTAssertEqual(r.last?.fact, "Kavi is their brother")
        XCTAssertTrue(MemoryExtraction.parse("NONE").isEmpty)
    }

    func testNextWeekdayOnSameDay() {
        let sunday = PlannerDay.date("2026-11-01")!.addingTimeInterval(3600 * 10)
        XCTAssertEqual(PlannerDay.key(AssistantAction.resolveDay("sunday", now: sunday)!), "2026-11-01")
        XCTAssertEqual(PlannerDay.key(AssistantAction.resolveDay("next sunday", now: sunday)!), "2026-11-08")
        XCTAssertEqual(PlannerDay.key(AssistantAction.resolveDay("tomorrow", now: sunday)!), "2026-11-02")
    }

    func testProductivityCommands() {
        XCTAssertEqual(AssistantAction.parse("focus | 45 | Physics revision").actions, [.focus(minutes: 45, title: "Physics revision")])
        XCTAssertEqual(AssistantAction.parse("focus | Maths | 30 min").actions, [.focus(minutes: 30, title: "Maths")])
        XCTAssertEqual(AssistantAction.parse("focus | 1 hour | Chemistry").actions, [.focus(minutes: 60, title: "Chemistry")])
        XCTAssertEqual(AssistantAction.parse("focus | Piano").actions, [.focus(minutes: 25, title: "Piano")])
        XCTAssertEqual(AssistantAction.parse("stopfocus").actions, [.stopFocus])
        XCTAssertEqual(AssistantAction.parse("claudeplan").actions, [.claudePlan])
        XCTAssertEqual(AssistantAction.parse("score | Chemistry | 2023 paper 1 | 34/50\nweak: organic, equilibrium").actions,
                       [.score(subject: "Chemistry", paper: "2023 paper 1", score: "34/50", weak: ["organic", "equilibrium"])])
        XCTAssertEqual(AssistantAction.parse("score | physics | 2023 paper 2 | 68% | weak: waves, optics").actions,
                       [.score(subject: "physics", paper: "2023 paper 2", score: "68%", weak: ["waves", "optics"])])
    }

    func testPaperScores() {
        XCTAssertEqual(PaperScore.parsePercent("68%"), 68)
        XCTAssertEqual(PaperScore.parsePercent("34/50"), 68)
        XCTAssertEqual(PaperScore.parsePercent("34 out of 50"), 68)
        XCTAssertNil(PaperScore.parsePercent("great"))
        let s = [PaperScore(day: "2026-10-01", subject: "Physics", paper: "A", percent: 50, weakTopics: ["Waves"]),
                 PaperScore(day: "2026-10-08", subject: "Physics", paper: "B", percent: 70, weakTopics: ["waves", "Optics"]),
                 PaperScore(day: "2026-10-05", subject: "Maths", paper: "C", percent: 80)]
        let sum = PaperStats.summary(s)
        XCTAssertEqual(sum.map(\.subject), ["Maths", "Physics"])
        XCTAssertEqual(sum[1].average, 60)
        XCTAssertEqual(sum[1].trend, 20)
        XCTAssertEqual(sum[1].weak, ["waves"])
    }

    func testHabitStreak() {
        func t(_ d: String, _ done: Bool) -> PlannerTask { PlannerTask(title: "Gym", day: d, done: done) }
        let tasks = [t("2026-10-25", false), t("2026-10-26", true), t("2026-10-27", true), t("2026-10-29", true), t("2026-10-30", false)]
        // Today (30th) not done yet doesn't break it; 29, 27, 26 done (28 had no gym); 25 undone stops it.
        XCTAssertEqual(HabitStreak.days(for: "gym", tasks: tasks, today: "2026-10-30"), 3)
        // Ticking today extends it.
        XCTAssertEqual(HabitStreak.days(for: "Gym", tasks: tasks.dropLast() + [t("2026-10-30", true)], today: "2026-10-30"), 4)
        XCTAssertEqual(HabitStreak.days(for: "Gym", tasks: tasks.map { var x = $0; x.done = true; return x }, today: "2026-10-30"), 5)
    }

    func testClaudeRouting() {
        var r = ClaudeRouter(projects: [.init(name: "MATHS"), .init(name: "MUSIC")])
        // Named outright.
        XCTAssertEqual(r.route("write the MATHS status report"), .project("MATHS"))
        XCTAssertEqual(r.route("compare maths and music"), .ask(["MATHS", "MUSIC"]))
        // Untrained profiles and no match: ask rather than guess.
        XCTAssertEqual(r.route("a document on human civilizations"), .ask(["MATHS", "MUSIC"]))
        // Learns from where requests went.
        r.learn("guide for receiving pallets and bin locations in the warehouse", project: "MUSIC")
        r.learn("warehouse picking and bin replenishment", project: "MUSIC")
        XCTAssertEqual(r.route("explain the warehouse bin layout"), .project("MUSIC"))
        r.learn("school mathematics society photography club", project: "MATHS")
        r.learn("school maths olympiad photography", project: "MATHS")
        XCTAssertEqual(r.route("plan the maths society photography exhibition"), .project("MATHS"))
        // Once both are trained, unrelated requests go to a new chat.
        for i in 0..<30 { r.learn("wordw\(i)", project: "MUSIC"); r.learn("wordr\(i)", project: "MATHS") }
        XCTAssertEqual(r.route("a document on human civilizations over the years"), .newChat)
        // Settings renames keep learned words for projects that stay.
        r.sync(names: ["MUSIC", "Personal"])
        XCTAssertEqual(r.projects.map(\.name), ["MUSIC", "Personal"])
        XCTAssertGreaterThan(r.projects[0].words.count, 10)
    }

    func testClaudeOptionsAndTriggers() {
        XCTAssertEqual(ClaudeRequestOptions.model(in: "use claude with opus 5.5 at low usage", default: "X"), "Opus 5.5")
        XCTAssertEqual(ClaudeRequestOptions.model(in: "use sonnet for this", default: "X"), "Sonnet")
        XCTAssertEqual(ClaudeRequestOptions.model(in: "write an essay", default: "Opus 5.5"), "Opus 5.5")
        XCTAssertEqual(ClaudeRequestOptions.effort(in: "opus 5.5 at low usage", default: nil), "Low")
        XCTAssertEqual(ClaudeRequestOptions.effort(in: "think with high effort", default: "Low"), "High")
        XCTAssertEqual(ClaudeRequestOptions.effort(in: "write it", default: "Low"), "Low")
        XCTAssertTrue(Assistant.wantsClaude("use claude desktop app to make me a document"))
        XCTAssertTrue(Assistant.wantsClaude("Ask Claude to draft the report"))
        XCTAssertFalse(Assistant.wantsClaude("what's left today"))
        XCTAssertEqual(AssistantAction.parse("claude | make a MUSIC guide").actions, [.claude("make a MUSIC guide")])
    }

    func testSearchAndOpen() {
        XCTAssertEqual(AssistantAction.parse("search | weather in london sunday").actions, [.search("weather in london sunday")])
        XCTAssertEqual(AssistantAction.parse("search what is left to do today").actions, [])
        XCTAssertEqual(AssistantAction.parse("search what is my schedule for Sunday").actions, [])
        XCTAssertEqual(AssistantAction.parse("open | spotify").actions, [.open("spotify")])
        XCTAssertEqual(WebTools.webURL("youtube.com")?.absoluteString, "https://youtube.com")
        XCTAssertNil(WebTools.webURL("spotify"))
    }

    func testRepeatAdd() {
        let a = AssistantAction.parse("add | daily until 2099-12-07 | Practice the piano").actions
        guard case .addRepeat(let w, _, let t)? = a.first else { return XCTFail("\(a)") }
        XCTAssertNil(w); XCTAssertEqual(t, "Practice the piano")
        let b = AssistantAction.parse("add | every monday and thursday | Gym").actions
        guard case .addRepeat(let w2, _, _)? = b.first else { return XCTFail("\(b)") }
        XCTAssertEqual(w2, [2, 5])
        XCTAssertEqual(AssistantAction.parse("add | sunday | Gym").actions, [.add(day: "sunday", title: "Gym")])
    }

    func testPromiseGuard() {
        XCTAssertTrue(Assistant.claimsChange("Understood. I'll ensure \"Practice the piano\" is scheduled daily."))
        XCTAssertTrue(Assistant.claimsChange("It is now scheduled for every day."))
        XCTAssertFalse(Assistant.claimsChange("Got it. I've noted that you intend to practise daily."))
        XCTAssertFalse(Assistant.claimsChange("You have 3 tasks left today."))
    }

    func testActionParsing() {
        let (text, actions) = AssistantAction.parse("Sure.\nACTION: add | 2026-10-31 | Gym 6pm\ndone | Physics paper class (online)\nforget that I study at night\nadd | sunday | Football 4pm")
        XCTAssertEqual(text, "Sure.")
        XCTAssertEqual(actions, [.add(day: "2026-10-31", title: "Gym 6pm"), .done(title: "Physics paper class (online)"),
                                 .forget("I study at night"), .add(day: "sunday", title: "Football 4pm")])
        XCTAssertEqual(AssistantAction.parse("add | Sunday football 4pm").actions, [.add(day: "sunday", title: "football 4pm")])
        XCTAssertEqual(AssistantAction.parse("remove | every week | Combined maths revision\nremove | saturday | Gym").actions,
                       [.removeEvery(title: "Combined maths revision"), .remove(day: "saturday", title: "Gym")])
        XCTAssertTrue(Assistant.claimsChange("I've removed the Combined Maths revision block for today."))
        XCTAssertTrue(Assistant.claimsChange("I added it."))
        XCTAssertFalse(Assistant.claimsChange("You have maths at 3pm. Want me to remove it?"))
        XCTAssertTrue(AssistantAction.parse("NONE").actions.isEmpty)
        XCTAssertTrue(AssistantAction.parse("Add some water to your day!").actions.isEmpty)
    }

    func testResolveDay() {
        let fri = PlannerDay.date("2026-10-30")!.addingTimeInterval(3600 * 9)
        func k(_ w: String) -> String? { AssistantAction.resolveDay(w, now: fri).map(PlannerDay.key) }
        XCTAssertEqual(k("today"), "2026-10-30")
        XCTAssertEqual(k("tomorrow"), "2026-10-31")
        XCTAssertEqual(k("sunday"), "2026-11-01")
        XCTAssertEqual(k("Wed"), "2026-11-04")
        XCTAssertEqual(k("friday"), "2026-10-30")
        XCTAssertEqual(k("2026-12-01"), "2026-12-01")
        XCTAssertNil(k("someday"))
    }

    func testKeywordSearchAndJournalChatNotes() {
        let v = tempVault()
        v.remember("Exam in data structures on Nov 12", in: "Studies", on: "2026-10-30")
        v.remember("Likes jazz", in: "Preferences", on: "2026-10-30")
        XCTAssertEqual(v.keywordSearch("when is my structures exam?", limit: 3).map(\.text), ["Exam in data structures on Nov 12"])
        v.logChat("Asked: hi", dayKey: "2026-10-30")
        XCTAssertTrue(v.read("Journal/2026-10-30")!.contains("## Chat notes\n- Asked: hi"))
        XCTAssertEqual(LocalModel.stripThinking("<think>hmm</think> Hello"), "Hello")
    }

    func testQuickCommands() {
        XCTAssertEqual(QuickCommand.match("remind me to call Methuka tomorrow at 7am"), [.remind(when: "remind me to call Methuka tomorrow at 7am", what: "Call Methuka")])
        XCTAssertEqual(QuickCommand.match("Remind me in 20 minutes to take the clothes out"), [.remind(when: "Remind me in 20 minutes to take the clothes out", what: "Take the clothes out")])
        XCTAssertNil(QuickCommand.match("remind me to call him"))
        XCTAssertEqual(QuickCommand.match("add gym tomorrow"), [.add(day: "tomorrow", title: "Gym")])
        XCTAssertEqual(QuickCommand.match("please add physics revision on friday"), [.add(day: "friday", title: "Physics revision")])
        XCTAssertEqual(QuickCommand.match("add chess club next tue"), [.add(day: "next tuesday", title: "Chess club")])
        XCTAssertNil(QuickCommand.match("add gym every monday"))
        XCTAssertEqual(QuickCommand.match("focus 45 on chemistry"), [.focus(minutes: 45, title: "Chemistry")])
        XCTAssertEqual(QuickCommand.match("start a 1 hour focus"), [.focus(minutes: 60, title: "Focus")])
        XCTAssertEqual(QuickCommand.match("stop focus"), [.stopFocus])
        XCTAssertEqual(QuickCommand.match("mark gym as done"), [.done(title: "gym")])
        XCTAssertEqual(QuickCommand.match("I finished the chemistry homework"), [.done(title: "chemistry homework")])
        XCTAssertEqual(QuickCommand.match("open Spotify"), [.open("Spotify")])
        XCTAssertNil(QuickCommand.match("open my physics notes"))
        XCTAssertEqual(QuickCommand.match("google f1 standings"), [.search("f1 standings")])
        XCTAssertNil(QuickCommand.match("what's left today?"))
        XCTAssertNil(QuickCommand.match("I want to study more this week"))
    }

    func testBuddySmarts() {
        XCTAssertTrue(BuddySmarts.needsThinking("plan my week"))
        XCTAssertTrue(BuddySmarts.needsThinking("How should I revise for chemistry?"))
        XCTAssertTrue(BuddySmarts.needsThinking("make me a study plan"))
        XCTAssertFalse(BuddySmarts.needsThinking("what's left today?"))
        XCTAssertFalse(BuddySmarts.needsThinking("add gym tomorrow"))
        XCTAssertTrue(BuddySmarts.isCorrection("no, I meant next Friday"))
        XCTAssertTrue(BuddySmarts.isCorrection("that's wrong"))
        XCTAssertTrue(BuddySmarts.isCorrection("you added the wrong task"))
        XCTAssertFalse(BuddySmarts.isCorrection("notes for physics"))
        XCTAssertFalse(BuddySmarts.isCorrection("nobody told me"))
        XCTAssertTrue(BuddySmarts.wantsOnboarding("Get to know me"))
        XCTAssertTrue(BuddySmarts.isSkip("skip"))
        XCTAssertTrue(BuddySmarts.isStop("stop."))
        XCTAssertEqual(BuddySmarts.onboarding.count, 10)
    }

    func testReviewFixes() {
        XCTAssertNil(QuickCommand.match("start revising physics"))
        XCTAssertFalse(BuddySmarts.isCorrection("no thanks"))
        XCTAssertFalse(BuddySmarts.isCorrection("no worries, that's fine"))
        XCTAssertTrue(BuddySmarts.isCorrection("no, tomorrow not today"))
    }

    func testLiteralTitlesAreTidied() {
        XCTAssertEqual(BuddySmarts.cleanTitle("The physics class at 7.30 pm"), "Physics class at 7:30pm")
        XCTAssertEqual(BuddySmarts.cleanTitle("a new chemistry session on wednesdays"), "Chemistry")
        let now = ISO8601DateFormatter().date(from: "2026-11-02T08:00:00Z")!
        guard case .addRepeat(let w, let until, let title) = BuddySmarts.tidy(.add(day: "wednesday", title: "The physics class at 7.30 pm for the next 4 weeks"), now: now) else {
            return XCTFail("should repeat")
        }
        XCTAssertEqual(title, "Physics class at 7:30pm")
        XCTAssertEqual(w, [4])
        XCTAssertEqual(PlannerDay.key(until), "2026-11-25")
        XCTAssertTrue(BuddySmarts.isUndoLast("remove that"))
        XCTAssertTrue(BuddySmarts.isUndoLast("undo it!"))
        XCTAssertFalse(BuddySmarts.isUndoLast("remove gym on monday"))
    }

    func testConversationStartsWithUser() {
        typealias M = LocalModel.Message
        let out = LocalModel.wellFormed([M(role: "system", content: "s"), M(role: "assistant", content: "morning"), M(role: "assistant", content: "evening"),
                                         M(role: "user", content: "a"), M(role: "assistant", content: "b"), M(role: "assistant", content: "c"), M(role: "user", content: "d")])
        XCTAssertEqual(out.map(\.role), ["system", "user", "assistant", "user"])
        XCTAssertTrue(out[0].content.contains("morning"))
        XCTAssertEqual(out[2].content, "b\n\nc")
    }

    func testMacControlCommands() {
        XCTAssertEqual(QuickCommand.match("run my morning routine shortcut"), [.shortcut("morning routine")])
        XCTAssertEqual(QuickCommand.match("volume 30"), [.volume("volume 30")])
        XCTAssertEqual(QuickCommand.match("mute"), [.volume("mute")])
        XCTAssertEqual(QuickCommand.match("pause the music"), [.media("pause the music")])
        XCTAssertEqual(QuickCommand.match("next song"), [.media("next song")])
        XCTAssertNil(QuickCommand.match("play football tomorrow at 5"))
        XCTAssertEqual(AssistantAction.parse("shortcut | Focus mode\nvolume | 40").actions, [.shortcut("Focus mode"), .volume("40")])
    }

    @MainActor func testWhatsAppReading() {
        let now = ISO8601DateFormatter().date(from: "2026-11-06T08:00:00Z")!
        let w = WhatsAppReader.wanted(in: "check Sam's whatsapp messages and use claude to do his requirements from yesterday", now: now)
        XCTAssertEqual(w?.contact, "Sam")
        XCTAssertEqual(w.flatMap { $0.day }.map(PlannerDay.key), "2026-11-05")
        XCTAssertEqual(WhatsAppReader.wanted(in: "read my whatsapp chat with Jordan", now: now)?.contact, "Jordan")
        XCTAssertNil(WhatsAppReader.wanted(in: "check his messages", now: now))
        let m = WhatsAppReader.parse("\u{200E}Replying to Sam.\n\u{200E}message, Call me, 5 November at 19:47, \u{200E}Received in chat")
        XCTAssertEqual(m, .init(fromMe: false, text: "Call me", day: "5 November", time: "19:47"))
        XCTAssertEqual(WhatsAppReader.parse("Your message, Ado me, 5 November at 19:51, Read")?.fromMe, true)
        XCTAssertNil(WhatsAppReader.parse("\u{200E}Missed voice call, 5 November at 19:46"))
        XCTAssertNil(WhatsAppReader.parse("message, \u{200E}This message was deleted., 5 November at 19:41"))
    }
}
