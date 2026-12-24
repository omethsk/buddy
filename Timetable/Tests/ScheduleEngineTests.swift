import XCTest
@testable import Timetable

final class ScheduleEngineTests: XCTestCase {
    let cal = TimeZoneConfig.calendar

    /// 2026-10-26 is a Monday.
    func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    func block(_ wd: Int, _ s: Int, _ e: Int, _ t: String) -> Block {
        Block(weekday: wd, start: s, end: e, title: t, category: .study)
    }

    func testCurrentAndNext() {
        let s = Schedule(blocks: [block(2, 600, 660, "A"), block(2, 660, 720, "B")])
        let r = ScheduleEngine.nowNext(schedule: s, date: date(2026, 10, 26, 10, 30))
        XCTAssertEqual(r.primary?.block.title, "A")
        XCTAssertEqual(r.next?.block.title, "B")
    }

    func testBoundaryBelongsToNextBlock() {
        let s = Schedule(blocks: [block(2, 600, 660, "A"), block(2, 660, 720, "B")])
        let r = ScheduleEngine.nowNext(schedule: s, date: date(2026, 10, 26, 11, 0))
        XCTAssertEqual(r.primary?.block.title, "B")
    }

    func testGapBetweenBlocks() {
        let s = Schedule(blocks: [block(2, 600, 660, "A"), block(2, 720, 780, "B")])
        let r = ScheduleEngine.nowNext(schedule: s, date: date(2026, 10, 26, 11, 30))
        XCTAssertNil(r.primary)
        XCTAssertEqual(r.next?.block.title, "B")
        XCTAssertEqual(r.next?.start, date(2026, 10, 26, 12, 0))
    }

    func testMidnightRollover() {
        let s = Schedule(blocks: [block(2, 1380, 1440, "Late Mon"), block(3, 290, 300, "Tue morning")])
        let late = ScheduleEngine.nowNext(schedule: s, date: date(2026, 10, 26, 23, 59))
        XCTAssertEqual(late.primary?.block.title, "Late Mon")
        XCTAssertEqual(late.next?.block.title, "Tue morning")
        XCTAssertEqual(late.next?.start, date(2026, 10, 27, 4, 50))

        let afterMidnight = ScheduleEngine.nowNext(schedule: s, date: date(2026, 10, 27, 0, 0))
        XCTAssertNil(afterMidnight.primary)
        XCTAssertEqual(afterMidnight.next?.block.title, "Tue morning")
    }

    func testOverlappingBlocks() {
        let s = Schedule(blocks: [block(1, 420, 780, "Physics"), block(1, 540, 660, "Client")])
        let r = ScheduleEngine.nowNext(schedule: s, date: date(2026, 11, 1, 10, 0))
        XCTAssertEqual(r.current.count, 2)
        XCTAssertEqual(r.primary?.block.title, "Client", "latest-starting block is primary")
        XCTAssertEqual(ScheduleEngine.overlaps(in: s).count, 1)
    }

    func testEmptyDayLooksAhead() {
        let s = Schedule(blocks: [block(4, 600, 660, "Wed thing")])
        let r = ScheduleEngine.nowNext(schedule: s, date: date(2026, 10, 26, 9, 0))
        XCTAssertNil(r.primary)
        XCTAssertEqual(r.next?.start, date(2026, 10, 28, 10, 0))
        XCTAssertTrue(ScheduleEngine.blocks(on: date(2026, 10, 26, 9, 0), in: s).isEmpty)
    }

    func testEmptySchedule() {
        let r = ScheduleEngine.nowNext(schedule: Schedule(blocks: []), date: Date())
        XCTAssertNil(r.primary)
        XCTAssertNil(r.next)
    }

    func testActiveFromRespected() {
        var b = block(4, 600, 660, "Later")
        b.activeFrom = date(2026, 11, 4, 0, 0)
        let s = Schedule(blocks: [b])
        XCTAssertTrue(ScheduleEngine.blocks(on: date(2026, 10, 28, 10, 0), in: s).isEmpty)
        XCTAssertEqual(ScheduleEngine.blocks(on: date(2026, 11, 4, 10, 0), in: s).count, 1)
    }

    func testValidation() {
        XCTAssertFalse(block(2, 600, 600, "zero").isValid)
        XCTAssertFalse(block(2, 700, 600, "reversed").isValid)
        XCTAssertTrue(block(2, 600, 601, "ok").isValid)
    }

    func testSeedIsValidWithNoOverlaps() {
        XCTAssertTrue(ScheduleEngine.overlaps(in: SeedData.schedule()).isEmpty)
        XCTAssertTrue(ScheduleEngine.invalidBlocks(in: SeedData.schedule()).isEmpty)
    }

    func testLanes() {
        let a = block(1, 420, 780, "A"), b = block(1, 540, 660, "B"), c = block(1, 800, 900, "C")
        let lanes = ScheduleEngine.lanes(for: [a, b, c])
        XCTAssertEqual(lanes[a.id]?.count, 2)
        XCTAssertEqual(lanes[b.id]?.lane, 1)
        XCTAssertEqual(lanes[c.id]?.count, 1)
    }
}
