import XCTest
@testable import Timetable

final class PlannerTests: XCTestCase {
    private func date(_ s: String) -> Date { PlannerDay.date(s)! }

    func testWeekStartsOnMonday() {
        // 2026-10-28 is a Wednesday.
        let days = PlannerDay.weekDays(containing: date("2026-10-28"))
        XCTAssertEqual(days.map(PlannerDay.key), ["2026-10-26", "2026-10-27", "2026-10-28", "2026-10-29", "2026-10-30", "2026-10-31", "2026-11-01"])
        XCTAssertEqual(PlannerDay.key(PlannerDay.weekStart(containing: date("2026-11-01"))), "2026-10-26")
        XCTAssertEqual(PlannerDay.key(PlannerDay.weekStart(containing: date("2026-10-28"), offset: 1)), "2026-11-02")
    }

    func testProgress() {
        XCTAssertNil(PlannerDay.progress([]))
        let tasks = [PlannerTask(title: "a", day: "2026-10-28", done: true), PlannerTask(title: "b", day: "2026-10-28")]
        XCTAssertEqual(PlannerDay.progress(tasks), 0.5)
    }

    func testOldFilesDecodeWithoutTasks() throws {
        let json = #"{"version":1,"blocks":[]}"#.data(using: .utf8)!
        let s = try ScheduleCodec.decode(json)
        XCTAssertTrue(s.tasks.isEmpty)
    }
}

final class TaskReminderTests: XCTestCase {
    private let cal = TimeZoneConfig.calendar
    private func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 10, day: d, hour: h, minute: m))! }

    func testSplitTaskTime() {
        XCTAssertEqual(QuickEntryParser.splitTaskTime("Call bank 5pm").title, "Call bank")
        XCTAssertEqual(QuickEntryParser.splitTaskTime("Call bank 5pm").minute, 17 * 60)
        XCTAssertEqual(QuickEntryParser.splitTaskTime("Essay at 17:30").minute, 17 * 60 + 30)
        XCTAssertEqual(QuickEntryParser.splitTaskTime("Essay at 17:30").title, "Essay")
        XCTAssertNil(QuickEntryParser.splitTaskTime("Read 20 pages").minute)
    }

    func testPlanSkipsDoneAndPast() {
        let tasks = [
            PlannerTask(title: "Bank", day: "2026-10-28", remindAt: 17 * 60),
            PlannerTask(title: "Done one", day: "2026-10-28", done: true, remindAt: 18 * 60),
            PlannerTask(title: "Earlier", day: "2026-10-28", remindAt: 9 * 60),
        ]
        let plan = TaskReminderPlanner.plan(tasks: tasks, now: at(28, 12), summaryMinute: 7 * 60, nudgeMinute: 21 * 60)
        let ids = plan.map(\.title)
        XCTAssertEqual(ids, ["☑️ Bank", "⏳ 2 left today"])  // summary at 07:00 already passed
    }

    func testSummaryTomorrow() {
        let tasks = [PlannerTask(title: "Gym", day: "2026-10-29")]
        let plan = TaskReminderPlanner.plan(tasks: tasks, now: at(28, 22), summaryMinute: 7 * 60, nudgeMinute: nil)
        XCTAssertEqual(plan.count, 1)
        XCTAssertEqual(plan[0].fire, at(29, 7))
        XCTAssertEqual(plan[0].kind, .summary)
    }
}

final class WeeklyTemplateTests: XCTestCase {
    private func d(_ s: String) -> Date { PlannerDay.date(s)! }

    func testFillsOnceAndKeepsWeekEditsLocal() {
        var s = Schedule(blocks: [], tasks: [
            PlannerTask(title: "Gym", day: "2026-10-26", done: true),   // Mon
            PlannerTask(title: "Read", day: "2026-10-28"),              // Wed
        ])
        s.taskTemplate = WeeklyTemplate.make(from: s.tasks, weekStart: d("2026-10-26"))
        s.plannedWeeks = ["2026-10-26"]
        XCTAssertEqual(s.taskTemplate.count, 2)

        XCTAssertTrue(WeeklyTemplate.fill(&s, weekContaining: d("2026-11-04"), today: d("2026-10-28")))
        let next = s.tasks.filter { $0.day >= "2026-11-02" }
        XCTAssertEqual(Set(next.map(\.day)), ["2026-11-02", "2026-11-04"])
        XCTAssertFalse(next.contains(where: \.done))

        // Deleting a task in that week sticks: the week isn't refilled.
        s.tasks.removeAll { $0.day == "2026-11-04" }
        XCTAssertFalse(WeeklyTemplate.fill(&s, weekContaining: d("2026-11-04"), today: d("2026-10-28")))
        XCTAssertFalse(s.tasks.contains { $0.day == "2026-11-04" })
        // Template unchanged.
        XCTAssertEqual(s.taskTemplate.count, 2)
    }

    func testPastWeeksNotFilled() {
        var s = Schedule(blocks: [])
        s.taskTemplate = [TemplateTask(title: "Gym", weekday: 2)]
        XCTAssertFalse(WeeklyTemplate.fill(&s, weekContaining: d("2026-10-19"), today: d("2026-10-28")))
    }
}

final class WeeklySummaryTests: XCTestCase {
    private func d(_ s: String) -> Date { PlannerDay.date(s)! }

    func testCountsStreakMissedAndScreenTime() {
        let s = Schedule(blocks: [], tasks: [
            PlannerTask(title: "Gym", day: "2026-10-26", done: true),
            PlannerTask(title: "Gym", day: "2026-10-27", done: true),
            PlannerTask(title: "Read", day: "2026-10-27", done: true),
            PlannerTask(title: "Read", day: "2026-10-28"),            // missed
            PlannerTask(title: "Gym", day: "2026-10-29"),             // today, open
            PlannerTask(title: "Gym", day: "2026-10-19"),             // last week, missed
        ])
        var log = ScreenTimeLog()
        log.days["2026-10-26"] = .init(seconds: 7 * 3600)
        log.days["2026-10-27"] = .init(seconds: 3 * 3600)
        let now = d("2026-10-29").addingTimeInterval(12 * 3600)
        let w = WeeklySummary.make(schedule: s, screen: log, weekContaining: now, now: now, limitMinutes: 360)
        XCTAssertEqual(w.done, 3); XCTAssertEqual(w.total, 5)
        XCTAssertEqual(w.previousProgress, 0)
        XCTAssertEqual(w.mostMissed.first?.0, "Read")
        XCTAssertEqual(w.streak, 0)  // yesterday (28th) wasn't finished
        XCTAssertEqual(w.daysOverLimit, 1)
        XCTAssertEqual(w.screenDailyAverage, 5 * 3600)
        XCTAssertTrue(w.notificationBody.contains("3/5 tasks done"))
    }

    func testLevels() {
        XCTAssertEqual(ScreenTimeLevel(seconds: 3600, limitMinutes: 360), .healthy)
        XCTAssertEqual(ScreenTimeLevel(seconds: 5 * 3600, limitMinutes: 360), .high)
        XCTAssertEqual(ScreenTimeLevel(seconds: 7 * 3600, limitMinutes: 360), .over)
    }

    func testWakeCheckIn() {
        var s = Schedule(blocks: [])
        let fri = "2026-10-30", thu = "2026-10-29"
        s.tasks = [
            PlannerTask(title: "Gym", day: fri, remindAt: 8 * 60),          // passed while away
            PlannerTask(title: "Call bank", day: fri, remindAt: 6 * 60),    // before lastAwake
            PlannerTask(title: "Lunch", day: fri, done: true, remindAt: 9 * 60),
            PlannerTask(title: "Revise", day: fri, remindAt: 11 * 60),      // upcoming
            PlannerTask(title: "Read", day: fri),
            PlannerTask(title: "Physics", day: thu),                         // yesterday, unticked
        ]
        let base = PlannerDay.date(fri)!
        let now = base.addingTimeInterval(10 * 3600)
        let c = WakeCheckIn.make(schedule: s, lastAwake: base.addingTimeInterval(7 * 3600), now: now)
        XCTAssertEqual(c.missed.map(\.title), ["Gym"])
        XCTAssertTrue(c.yesterday.isEmpty, "same day wake shouldn't ask about yesterday")
        XCTAssertEqual(c.upcoming.map(\.title), ["Revise"])
        XCTAssertEqual(c.untimedLeft, 1)

        let overnight = WakeCheckIn.make(schedule: s, lastAwake: PlannerDay.date(thu)!.addingTimeInterval(23 * 3600), now: now)
        XCTAssertEqual(overnight.missed.map(\.title), ["Call bank", "Gym"])
        XCTAssertEqual(overnight.yesterday.map(\.title), ["Physics"])
        XCTAssertTrue(overnight.summary!.body.contains("While you were away"))

        // Untimed tasks borrow the time of the timetable block with the same name (Friday = weekday 6).
        s.blocks = [Block(weekday: 6, start: 17 * 60, end: 19 * 60, title: "Read", category: .study)]
        let evening = WakeCheckIn.make(schedule: s, lastAwake: base.addingTimeInterval(16 * 3600), now: base.addingTimeInterval(20 * 3600))
        XCTAssertEqual(evening.missed.map(\.title), ["Read"])
        XCTAssertEqual(evening.label(evening.missed[0]), TimeFormat.clock(17 * 60) + "–" + TimeFormat.clock(19 * 60))
        let before = WakeCheckIn.make(schedule: s, lastAwake: base.addingTimeInterval(14 * 3600), now: base.addingTimeInterval(16 * 3600))
        XCTAssertEqual(before.upcoming.map(\.title), ["Read"])
    }
}
