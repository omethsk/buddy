import XCTest
@testable import Timetable

final class PersistenceTests: XCTestCase {
    var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testJSONRoundTrip() throws {
        let seed = SeedData.schedule()
        let decoded = try ScheduleCodec.decode(try ScheduleCodec.encode(seed))
        XCTAssertEqual(decoded, seed)
    }

    func testFirstLaunchSeeds() {
        let repo = ScheduleRepository(directory: dir)
        let (s, result) = repo.load()
        XCTAssertEqual(result, .seeded)
        XCTAssertFalse(s.blocks.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo.fileURL.path))
        XCTAssertEqual(repo.load().1, .loaded)
    }

    func testCorruptFileFallsBackAndBacksUp() throws {
        let repo = ScheduleRepository(directory: dir)
        try Data("{ not json".utf8).write(to: repo.fileURL)
        let (s, result) = repo.load()
        XCTAssertEqual(s, SeedData.schedule().withIDs(of: s))
        guard case .recoveredFromCorruption(let backup) = result else { return XCTFail("expected recovery") }
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "{ not json")
    }

    func testSaveAndReload() throws {
        let repo = ScheduleRepository(directory: dir)
        let s = Schedule(blocks: [Block(weekday: 2, start: 60, end: 120, title: "X", category: .gym, alertMinutesBefore: nil)])
        try repo.save(s)
        XCTAssertEqual(repo.load().0, s)
    }
}

private extension Schedule {
    /// Seed blocks get fresh UUIDs each time; copy IDs so equality compares content.
    func withIDs(of other: Schedule) -> Schedule {
        var copy = self
        for i in copy.blocks.indices where i < other.blocks.count { copy.blocks[i].id = other.blocks[i].id }
        return copy
    }
}

final class NotificationPlannerTests: XCTestCase {
    let cal = TimeZoneConfig.calendar
    func date(_ d: Int, _ h: Int, _ m: Int) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 10, day: d, hour: h, minute: m))!
    }

    func testWindowIs48HoursAndLeadTimeApplied() {
        // Every day 10:00–11:00 with a 5 min alert.
        let s = Schedule(blocks: (1...7).map { Block(weekday: $0, start: 600, end: 660, title: "D\($0)", category: .study) })
        let plan = NotificationPlanner.plan(schedule: s, now: date(26, 9, 0))
        XCTAssertEqual(plan.count, 2) // Mon 9:55, Tue 9:55 (Wed 9:55 is 48h55m out)
        XCTAssertEqual(plan.first?.fireDate, date(26, 9, 55))
    }

    func testPastAlertsSkippedAndNilAlertIgnored() {
        var b = Block(weekday: 2, start: 600, end: 660, title: "A", category: .study)
        let s1 = Schedule(blocks: [b])
        XCTAssertEqual(NotificationPlanner.plan(schedule: s1, now: date(26, 9, 50)).first?.fireDate, date(26, 9, 55))
        XCTAssertTrue(NotificationPlanner.plan(schedule: s1, now: date(26, 9, 58)).isEmpty, "alert already passed; next Monday is outside 48h")
        b.alertMinutesBefore = nil
        XCTAssertTrue(NotificationPlanner.plan(schedule: Schedule(blocks: [b]), now: date(26, 0, 0)).isEmpty)
    }

    func testCapStaysUnder64() {
        // 30 blocks a day → far more than 64 in 48h.
        let blocks = (1...7).flatMap { wd in (0..<30).map { Block(weekday: wd, start: 300 + $0 * 30, end: 320 + $0 * 30, title: "B", category: .study) } }
        let plan = NotificationPlanner.plan(schedule: Schedule(blocks: blocks), now: date(26, 0, 0))
        XCTAssertLessThan(plan.count, NotificationPlanner.maxPending)
        XCTAssertEqual(plan.map(\.fireDate), plan.map(\.fireDate).sorted())
        XCTAssertEqual(Set(plan.map(\.identifier)).count, plan.count)
    }
}
