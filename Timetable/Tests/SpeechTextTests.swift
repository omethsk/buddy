import XCTest
@testable import Timetable

final class SpeechTextTests: XCTestCase {
    func n(_ s: String) -> String { SpeechText.normalize(s) }

    func testTimes() {
        XCTAssertEqual(n("Meet at 11:30."), "Meet at eleven thirty.")
        XCTAssertEqual(n("at 9:05"), "at nine oh five")
        XCTAssertEqual(n("at 7:00"), "at seven o'clock")
        XCTAssertEqual(n("by 22:15"), "by ten fifteen p m")
        XCTAssertEqual(n("9.30am start"), "nine thirty a m start")
        XCTAssertEqual(n("at 5pm"), "at five p m")
    }

    func testDates() {
        XCTAssertEqual(n("On 4th July 2026"), "On the fourth of July, twenty twenty-six")
        XCTAssertEqual(n("July 4, 2026"), "the fourth of July, twenty twenty-six")
        XCTAssertEqual(n("2026-07-04"), "the fourth of July, twenty twenty-six")
        XCTAssertEqual(n("4/7/2026"), "the fourth of July, twenty twenty-six")
        XCTAssertEqual(n("on 17 Dec"), "on the seventeenth of December")
        XCTAssertEqual(n("Among the Clefs ‘26"), "Among the Clefs twenty twenty-six")
    }

    func testYears() {
        XCTAssertEqual(n("in 2026"), "in twenty twenty-six")
        XCTAssertEqual(n("in 2005"), "in two thousand and five")
        XCTAssertEqual(n("in 1999"), "in nineteen ninety-nine")
    }

    func testPhones() {
        XCTAssertEqual(n("Call 077 123 4567"), "Call oh double seven, one two three, four five six seven")
        XCTAssertEqual(n("Call 0771234567"), "Call oh double seven, one two three, four five six seven")
        XCTAssertEqual(n("+44 77 111 2345"), "plus four four, double seven, triple one, two three four five")
    }

    func testNamesAndTitles() {
        XCTAssertEqual(n("Mr. P.A.D.P Nishantha"), "Mister P A D P Nishantha")
        XCTAssertEqual(n("Mrs. Priyanthi Sudusinghe"), "Missus Priyanthi Sudusinghe")
        SpeechText.custom = [("Methuka", "Meh-thoo-ka")]
        XCTAssertEqual(n("Methuka Warusavithana"), "Meh-thoo-ka Warusavithana")
        SpeechText.custom = []
    }

    func testMoneyAndMisc() {
        XCTAssertEqual(n("Rs. 1,500"), "one thousand five hundred rupees")
        XCTAssertEqual(n("50% done"), "50 percent done")
        XCTAssertEqual(n("1). Synchronising"), "1. Synchronising")
    }
}
