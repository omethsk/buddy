import XCTest
@testable import Timetable

@MainActor
final class GreetingHistoryTests: XCTestCase {
    func testNoRepeatsUntilPoolUsedUp() {
        UserDefaults.standard.removeObject(forKey: "greetingsUsed")
        let pool = ["Hello, {n}.", "Morning, {n}.", "Yes, {n}?"]
        var seen = Set<String>()
        for _ in pool { let p = GreetingHistory.pick(pool)!; XCTAssertFalse(seen.contains(p)); seen.insert(p)
            GreetingHistory.add(p.replacingOccurrences(of: "{n}", with: "sir")) }
        XCTAssertNotNil(GreetingHistory.pick(pool))
        UserDefaults.standard.removeObject(forKey: "greetingsUsed")
    }
}
