import Foundation
import XCTest
@testable import AmazoflowCore

// Port of the "Backoff" group in test/sync_client_test.dart, plus Retry-After parsing edge cases.
// Randomness is injected (AFTestRandom), so nothing depends on the system generator.

final class BackoffTests: XCTestCase {
    func testDoublesFromOneSecondWithJitterAndCapsAtTenMinutes() {
        let random = AFTestRandom(seed: 1)
        var backoff = AFBackoff(randomUnit: { random.next() })
        for attempt in 0..<15 {
            let capMs = min(600_000, 1000 * (1 << attempt))
            let delayMs = (backoff.next() * 1000).rounded()
            XCTAssertGreaterThanOrEqual(delayMs, Double(capMs / 2), "attempt \(attempt)")
            XCTAssertLessThanOrEqual(delayMs, Double(capMs), "attempt \(attempt)")
        }
        XCTAssertEqual(backoff.attempt, 15)
    }

    func testDelayIsHalfTheCapAtZeroJitterAndTheCapAtFullJitter() {
        // randomUnit is in [0, 1): 0 gives the bottom of the range, just below 1 the top.
        var low = AFBackoff(randomUnit: { 0 })
        var high = AFBackoff(randomUnit: { 0.999_999 })
        for attempt in 0..<12 {
            let capMs = Double(min(600_000, 1000 * (1 << attempt)))
            XCTAssertEqual(low.next() * 1000, capMs / 2, accuracy: 0.5, "attempt \(attempt)")
            XCTAssertEqual(high.next() * 1000, capMs, accuracy: 1.0, "attempt \(attempt)")
        }
    }

    func testCapHoldsAtTenMinutesForLargeAttempts() {
        var backoff = AFBackoff(randomUnit: { 0 })
        var last: TimeInterval = 0
        for _ in 0..<40 {
            last = backoff.next()
        }
        XCTAssertEqual(last, 300, accuracy: 0.001) // cap 600 s, jittered down to its half
    }

    func testRetryAfterWinsWhenLongerAndResetStartsOver() {
        let random = AFTestRandom(seed: 1)
        var backoff = AFBackoff(randomUnit: { random.next() })
        XCTAssertEqual(backoff.next(retryAfter: 90), 90)
        backoff.reset()
        XCTAssertEqual(backoff.attempt, 0)
        XCTAssertLessThanOrEqual(backoff.next(), 1.0)
    }

    func testShorterRetryAfterIsIgnored() {
        var backoff = AFBackoff(randomUnit: { 0.5 })
        // First cap is 1 s, jittered to 0.75 s. A 0.25 s hint is shorter, so it loses.
        XCTAssertEqual(backoff.next(retryAfter: 0.25), 0.75, accuracy: 0.001)
        XCTAssertEqual(backoff.next(retryAfter: 0), 1.5, accuracy: 0.001)
    }

    func testParsesRetryAfterDates() {
        let now = AFISO8601.parse("2026-12-02T12:00:00.000Z")!
        XCTAssertEqual(afParseRetryAfter("Wed, 02 Dec 2026 12:01:00 GMT", now: now), 60)
        XCTAssertNil(afParseRetryAfter("nonsense", now: now))
    }

    func testParsesOtherHTTPDateFormsAndClampsPastDates() {
        let now = AFISO8601.parse("2026-12-02T12:00:00.000Z")!
        XCTAssertEqual(afParseRetryAfter("Wednesday, 02-Dec-26 12:01:00 GMT", now: now), 60)
        XCTAssertEqual(afParseRetryAfter("Wed Dec  2 12:01:00 2026", now: now), 60)
        XCTAssertEqual(afParseRetryAfter("Wed, 02 Dec 2026 11:00:00 GMT", now: now), 0)
    }

    func testParsesIntegerSecondsAndAbsentValues() {
        let now = AFISO8601.parse("2026-12-02T12:00:00.000Z")!
        XCTAssertEqual(afParseRetryAfter("42", now: now), 42)
        XCTAssertEqual(afParseRetryAfter(" 7 ", now: now), 7)
        XCTAssertEqual(afParseRetryAfter("-5", now: now), 0)
        XCTAssertEqual(afParseRetryAfter("", now: now), nil)
        XCTAssertNil(afParseRetryAfter(nil, now: now))
        XCTAssertNil(afParseRetryAfter("Wed, 31 Feb 2026 12:01:00 GMT", now: now))
    }
}
