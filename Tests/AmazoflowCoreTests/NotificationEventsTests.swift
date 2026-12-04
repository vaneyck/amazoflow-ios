import XCTest
@testable import AmazoflowCore

// Ports of the parser-level cases in test/notifications_test.dart, plus parser-level checks of the
// malformed-event and iOS-shape cases that the Dart tests run through the core.

private let nid = "n_abcdefghijklmnopqrst"    // valid: n_ + 20 chars from [a-z2-7]
private let nid2 = "n_abcdefghijklmnopqrsu"
/// 2026-12-02T12:00:00Z, the epoch second used throughout the Dart tests.
private let noon = Date(timeIntervalSince1970: 1_796_212_800)
private let fallback = Date(timeIntervalSince1970: 1_000)

private func parse(_ raw: AFJSON, fallbackAt: Date = fallback) -> AFParsedPendingEvent? {
    AFPendingEventParser.parse(raw, fallbackAt: fallbackAt)
}

final class NotificationEventsTests: XCTestCase {

    // MARK: Ported from notifications_test.dart ("the parser accepts both platform shapes")

    func testParserAcceptsBothPlatformShapes() {
        let android = parse(["nid": nid, "ts": "2026-12-02T12:00:00.000Z", "origin": "push",
                             "dl": "https://a.test"], fallbackAt: noon)
        XCTAssertEqual(android?.type, "opened")
        XCTAssertEqual(android?.deepLink, "https://a.test")
        XCTAssertEqual(android?.isOpen, true)

        let ios = parse(["nid": nid, "type": "dismissed", "at": 1_796_212_800_000.0,
                         "m": #"{"k":"v"}"#])
        XCTAssertEqual(ios?.type, "dismissed")
        XCTAssertEqual(ios?.isOpen, false)
        XCTAssertEqual(ios?.metadata?["k"] as? String, "v")
        XCTAssertEqual(ios?.metadata?.count, 1)
        XCTAssertEqual(ios?.at, Date(timeIntervalSince1970: 1_796_212_800))
    }

    // MARK: Parser cases derived from the Dart core tests

    func testIOSShapeMillisecondTimeAndMetadataTextBecomeObject() {
        let event = parse(["nid": nid, "type": "opened", "at": 1_796_212_800_500.0,
                           "m": #"{"campaign":"spring","n":2}"#])
        XCTAssertEqual(event?.at, Date(timeIntervalSince1970: 1_796_212_800.5))
        XCTAssertEqual(event?.metadata?["campaign"] as? String, "spring")
        XCTAssertEqual(event?.metadata?["n"] as? Int, 2)
    }

    func testMetadataDictionaryIsAcceptedAsIs() {
        let event = parse(["nid": nid, "m": ["campaign": "spring"]])
        XCTAssertEqual(event?.metadata?["campaign"] as? String, "spring")
    }

    func testMetadataThatIsNotAnObjectIsNil() {
        XCTAssertNil(parse(["nid": nid, "m": "[1,2]"])?.metadata)
        XCTAssertNil(parse(["nid": nid, "m": "not json"])?.metadata)
        XCTAssertNil(parse(["nid": nid, "m": ""])?.metadata)
        XCTAssertNil(parse(["nid": nid, "m": 42])?.metadata)
        XCTAssertNil(parse(["nid": nid])?.metadata)
    }

    func testMalformedEventsAreRejected() {
        XCTAssertNil(parse(["type": "opened", "nid": "not-a-nid", "at": 1.0]))
        XCTAssertNil(parse(["type": "exploded", "nid": nid]))
        XCTAssertNil(parse(["type": "action_tapped", "nid": nid]))
    }

    func testEventWithoutUsableTimeFallsBackToClock() {
        let event = parse(["nid": nid2, "ts": "garbage"])
        XCTAssertNotNil(event)
        XCTAssertEqual(event?.nid, nid2)
        XCTAssertEqual(event?.at, fallback)
    }

    // MARK: nid

    func testNidMustMatchContract() {
        XCTAssertNotNil(parse(["nid": "n_abcdefghijklmnopqrst"]))
        XCTAssertNil(parse(["nid": "n_abcdefghijklmnopqrs"]), "19 characters")
        XCTAssertNil(parse(["nid": "n_abcdefghijklmnopqrstu"]), "21 characters")
        XCTAssertNil(parse(["nid": "n_ABCDEFGHIJKLMNOPQRST"]), "uppercase")
        XCTAssertNil(parse(["nid": "n_abcdefghijklmnopqrs0"]), "0 is outside base32")
        XCTAssertNil(parse(["nid": "x_abcdefghijklmnopqrst"]), "wrong prefix")
        XCTAssertNil(parse(["nid": 5]), "not a string")
        XCTAssertNil(parse(["type": "opened"]), "missing")
    }

    // MARK: type

    func testMissingOrNullTypeMeansOpened() {
        XCTAssertEqual(parse(["nid": nid])?.type, "opened")
        XCTAssertEqual(parse(["nid": nid, "type": NSNull()])?.type, "opened")
    }

    func testTypeMustBeKnownString() {
        XCTAssertEqual(parse(["nid": nid, "type": "dismissed"])?.type, "dismissed")
        XCTAssertNil(parse(["nid": nid, "type": "delivered"]))
        XCTAssertNil(parse(["nid": nid, "type": 5]))
    }

    func testActionTappedNeedsUsableActionId() {
        let ok = parse(["nid": nid, "type": "action_tapped", "actionId": "reply"])
        XCTAssertEqual(ok?.type, "action_tapped")
        XCTAssertEqual(ok?.actionId, "reply")
        XCTAssertEqual(ok?.isOpen, true)

        XCTAssertNil(parse(["nid": nid, "type": "action_tapped"]), "missing actionId")
        XCTAssertNil(parse(["nid": nid, "type": "action_tapped", "actionId": ""]), "empty actionId")
        XCTAssertNil(parse(["nid": nid, "type": "action_tapped", "actionId": "a|b"]), "pipe in actionId")
        XCTAssertNil(parse(["nid": nid, "type": "action_tapped", "actionId": 3]), "not a string")
    }

    func testActionIdIsDroppedForOtherTypes() {
        XCTAssertNil(parse(["nid": nid, "type": "opened", "actionId": "reply"])?.actionId)
        XCTAssertNil(parse(["nid": nid, "type": "dismissed", "actionId": "reply"])?.actionId)
    }

    // MARK: time

    func testTsIsPreferredOverAt() {
        let event = parse(["nid": nid, "ts": "2026-12-02T12:00:00.000Z", "at": 5_000.0])
        XCTAssertEqual(event?.at, noon)
    }

    func testUnparseableTsFallsBackToAt() {
        let event = parse(["nid": nid, "ts": "garbage", "at": 1_796_212_800_000.0])
        XCTAssertEqual(event?.at, noon)
    }

    func testAtAcceptsIntegersAndDoubles() {
        XCTAssertEqual(parse(["nid": nid, "at": 1_796_212_800_000])?.at, noon)
        XCTAssertEqual(parse(["nid": nid, "at": 1_796_212_800_000.0])?.at, noon)
    }

    func testFractionalMillisecondsAreTruncatedLikeDart() {
        XCTAssertEqual(parse(["nid": nid, "at": 1_796_212_800_500.9])?.at,
                       Date(timeIntervalSince1970: 1_796_212_800.5))
    }

    func testBooleanIsNotATime() {
        XCTAssertEqual(parse(["nid": nid, "at": true], fallbackAt: fallback)?.at, fallback)
    }

    func testNoUsableTimeUsesFallback() {
        XCTAssertEqual(parse(["nid": nid], fallbackAt: fallback)?.at, fallback)
    }

    func testIsoWithOffsetIsConvertedToUTC() {
        XCTAssertEqual(parse(["nid": nid, "ts": "2026-12-02T14:00:00+02:00"])?.at, noon)
        XCTAssertEqual(parse(["nid": nid, "ts": "2026-12-02T10:30:00-01:30"])?.at, noon)
        XCTAssertEqual(parse(["nid": nid, "ts": "2026-12-02T12:00:00+0000"])?.at, noon)
    }

    func testIsoFractionsAndOptionalParts() {
        XCTAssertEqual(parse(["nid": nid, "ts": "2026-12-02T12:00:00.5Z"])?.at,
                       Date(timeIntervalSince1970: 1_796_212_800.5))
        XCTAssertEqual(parse(["nid": nid, "ts": "2026-12-02T12:00Z"])?.at, noon)
        XCTAssertEqual(parse(["nid": nid, "ts": "2026-12-02 12:00:00Z"])?.at, noon)
        let millis = parse(["nid": nid, "ts": "2026-12-02T12:00:00.120Z"])?.at
        XCTAssertEqual(millis?.timeIntervalSince1970 ?? 0, 1_796_212_800.12, accuracy: 1e-6)
    }

    func testIsoRejectsInvalidDates() {
        XCTAssertEqual(parse(["nid": nid, "ts": "2026-02-30T00:00:00Z"], fallbackAt: fallback)?.at, fallback)
        XCTAssertEqual(parse(["nid": nid, "ts": "2027-02-29T00:00:00Z"], fallbackAt: fallback)?.at, fallback)
        XCTAssertEqual(parse(["nid": nid, "ts": "2026-13-01T00:00:00Z"], fallbackAt: fallback)?.at, fallback)
        XCTAssertEqual(parse(["nid": nid, "ts": "2026-12-02T25:00:00Z"], fallbackAt: fallback)?.at, fallback)
        XCTAssertEqual(parse(["nid": nid, "ts": "2026-12-02T12:00:00Zjunk"], fallbackAt: fallback)?.at, fallback)
    }

    func testLeapDayIsAccepted() {
        XCTAssertNotNil(parse(["nid": nid, "ts": "2028-02-29T00:00:00Z"])?.at)
        XCTAssertEqual(parse(["nid": nid, "ts": "1970-01-01T00:00:00Z"])?.at, Date(timeIntervalSince1970: 0))
    }

    // MARK: dl

    func testDeepLinkIsKeptOnlyWhenNonEmptyString() {
        XCTAssertEqual(parse(["nid": nid, "dl": "https://x.test/a"])?.deepLink, "https://x.test/a")
        XCTAssertNil(parse(["nid": nid, "dl": ""])?.deepLink)
        XCTAssertNil(parse(["nid": nid, "dl": 3])?.deepLink)
        XCTAssertNil(parse(["nid": nid])?.deepLink)
    }

    // MARK: toOpen

    func testToOpenCopiesEveryField() {
        let event = parse(["nid": nid, "type": "action_tapped", "actionId": "reply",
                           "at": 1_796_212_800_000.0, "dl": "https://x.test/a", "m": #"{"a":1}"#])
        let open = event?.toOpen()
        XCTAssertEqual(open?.nid, nid)
        XCTAssertEqual(open?.type, "action_tapped")
        XCTAssertEqual(open?.at, noon)
        XCTAssertEqual(open?.actionId, "reply")
        XCTAssertEqual(open?.deepLink, "https://x.test/a")
        XCTAssertEqual(open?.metadata?["a"] as? Int, 1)
    }

    // MARK: AFNotificationOpen equality

    func testNotificationOpenEqualityComparesMetadataByContent() {
        let a = AFNotificationOpen(nid: nid, type: "opened", at: noon,
                                   metadata: ["x": 1, "y": "two"])
        let b = AFNotificationOpen(nid: nid, type: "opened", at: noon,
                                   metadata: ["y": "two", "x": 1])
        XCTAssertEqual(a, b)
    }

    func testNotificationOpenEqualityDetectsDifferences() {
        let base = AFNotificationOpen(nid: nid, type: "opened", at: noon, metadata: ["x": 1])
        XCTAssertNotEqual(base, AFNotificationOpen(nid: nid2, type: "opened", at: noon, metadata: ["x": 1]))
        XCTAssertNotEqual(base, AFNotificationOpen(nid: nid, type: "action_tapped", at: noon, metadata: ["x": 1]))
        XCTAssertNotEqual(base, AFNotificationOpen(nid: nid, type: "opened", at: fallback, metadata: ["x": 1]))
        XCTAssertNotEqual(base, AFNotificationOpen(nid: nid, type: "opened", at: noon, metadata: ["x": 2]))
        XCTAssertNotEqual(base, AFNotificationOpen(nid: nid, type: "opened", at: noon, metadata: nil))
    }

    func testNotificationOpenEqualityComparesActionAndLink() {
        let a = AFNotificationOpen(nid: nid, type: "action_tapped", at: noon, actionId: "a")
        XCTAssertNotEqual(a, AFNotificationOpen(nid: nid, type: "action_tapped", at: noon, actionId: "b"))
        let l = AFNotificationOpen(nid: nid, type: "opened", at: noon, deepLink: "https://a.test")
        XCTAssertNotEqual(l, AFNotificationOpen(nid: nid, type: "opened", at: noon))
    }

    // MARK: isOpen

    func testIsOpenIsFalseOnlyForDismissal() {
        XCTAssertTrue(AFParsedPendingEvent(nid: nid, type: "opened", at: noon).isOpen)
        XCTAssertTrue(AFParsedPendingEvent(nid: nid, type: "action_tapped", at: noon, actionId: "a").isOpen)
        XCTAssertFalse(AFParsedPendingEvent(nid: nid, type: "dismissed", at: noon).isOpen)
    }
}
