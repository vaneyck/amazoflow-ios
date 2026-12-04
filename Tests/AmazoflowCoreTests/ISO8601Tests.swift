import Foundation
import XCTest
@testable import AmazoflowCore

final class ISO8601Tests: XCTestCase {
    private func date(ms: Int64) -> Date {
        Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    func testFormatsEpochAndWireExample() {
        XCTAssertEqual(AFISO8601.string(Date(timeIntervalSince1970: 0)),
                       "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(AFISO8601.string(Date(timeIntervalSince1970: -1)),
                       "1969-12-31T23:59:59.000Z")
        // date -u -d "2026-12-02T18:00:03Z" +%s
        XCTAssertEqual(AFISO8601.string(date(ms: 1_796_234_403_120)),
                       "2026-12-02T18:00:03.120Z")
    }

    func testAlwaysThreeFractionalDigitsAndTruncatesSubMillisecond() {
        XCTAssertEqual(AFISO8601.string(Date(timeIntervalSince1970: 1.9999)),
                       "1970-01-01T00:00:01.999Z")
        XCTAssertEqual(AFISO8601.string(Date(timeIntervalSince1970: 1.5)),
                       "1970-01-01T00:00:01.500Z")
        XCTAssertEqual(AFISO8601.string(Date(timeIntervalSince1970: 1.12)),
                       "1970-01-01T00:00:01.120Z")
    }

    func testLeapDayAndCenturyBoundaries() {
        // date -u -d "2000-02-29T00:00:00Z" +%s
        XCTAssertEqual(AFISO8601.string(Date(timeIntervalSince1970: 951_782_400)),
                       "2000-02-29T00:00:00.000Z")
        XCTAssertEqual(AFISO8601.parse("2000-02-29T00:00:00Z")?.timeIntervalSince1970, 951_782_400)
        XCTAssertNil(AFISO8601.parse("1900-02-29T00:00:00Z"))
        XCTAssertNotNil(AFISO8601.parse("2000-02-29T00:00:00Z"))
    }

    func testRoundTripForMillisecondAlignedDates() {
        let samples: [Int64] = [
            0, 1, 999, 1_000, 1_120, 1_796_234_403_120, 1_700_000_000_001,
            951_782_400_500, 253_402_300_799_999,
        ]
        for ms in samples {
            let original = date(ms: ms)
            let text = AFISO8601.string(original)
            let parsed = AFISO8601.parse(text)
            XCTAssertNotNil(parsed, text)
            XCTAssertEqual(parsed?.timeIntervalSince1970 ?? .nan,
                           original.timeIntervalSince1970, accuracy: 0.0005, text)
            XCTAssertEqual(AFISO8601.string(parsed ?? original), text)
        }
    }

    func testParsesWithAndWithoutFractionAndZOrOffset() {
        let expected = date(ms: 1_796_234_403_120)
        XCTAssertEqual(AFISO8601.parse("2026-12-02T18:00:03.120Z"), expected)
        XCTAssertEqual(AFISO8601.parse("2026-12-02T20:00:03.120+02:00"), expected)
        XCTAssertEqual(AFISO8601.parse("2026-12-02T12:30:03.120-05:30"), expected)
        XCTAssertEqual(AFISO8601.parse("2026-12-02T18:00:03Z"),
                       Date(timeIntervalSince1970: 1_796_234_403))
        XCTAssertEqual(AFISO8601.parse("2026-12-02T18:00:03+00:00"),
                       Date(timeIntervalSince1970: 1_796_234_403))
    }

    func testParsesShortAndLongFractions() {
        let base = 1_796_234_403.0
        func epoch(_ text: String) -> Double {
            AFISO8601.parse(text)?.timeIntervalSince1970 ?? .nan
        }
        XCTAssertEqual(epoch("2026-12-02T18:00:03.5Z"), base + 0.5, accuracy: 1e-9)
        XCTAssertEqual(epoch("2026-12-02T18:00:03.12Z"), base + 0.12, accuracy: 1e-9)
        XCTAssertEqual(epoch("2026-12-02T18:00:03.123456789Z"), base + 0.123, accuracy: 1e-9)
    }

    func testRejectsInvalidInput() {
        let bad = [
            "",
            "2026-12-02",
            "2026-12-02 18:00:03Z",
            "2026-12-02T18:00:03",          // no zone
            "2026-12-02T18:00:03.Z",        // dot with no digits
            "2026-12-02T18:00:03.120",      // no zone after fraction
            "2026-12-02T18:00:03.120Zx",    // trailing garbage
            "2026-12-02T18:00:03.120+0200", // offset without colon
            "2026-13-02T18:00:03Z",         // month 13
            "2026-00-02T18:00:03Z",
            "2026-02-30T18:00:03Z",         // 30 February
            "2025-02-29T18:00:03Z",         // not a leap year
            "2026-12-32T18:00:03Z",
            "2026-12-02T24:00:03Z",
            "2026-12-02T18:60:03Z",
            "2026-12-02T18:00:60Z",
            "2026-12-02T18:00:03+24:00",
            "2026-12-02T18:00:03+02:60",
            "２026-12-02T18:00:03Z",        // full-width digit
            "not a date",
        ]
        for text in bad {
            XCTAssertNil(AFISO8601.parse(text), text)
        }
    }

    func testNonFiniteAndHugeDatesDoNotTrap() {
        XCTAssertEqual(AFISO8601.string(Date(timeIntervalSince1970: .nan)),
                       "1970-01-01T00:00:00.000Z")
        XCTAssertFalse(AFISO8601.string(Date.distantFuture).isEmpty)
        XCTAssertFalse(AFISO8601.string(Date.distantPast).isEmpty)
    }
}
