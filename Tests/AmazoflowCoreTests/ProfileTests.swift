import Foundation
import XCTest
@testable import AmazoflowCore

/// Port of the profile tests in test/core_test.dart that need no core harness (`profile has the
/// M1 groups`, `profileDelta and hash are order independent`), plus tests of the canonical JSON,
/// the hash and the build rules in lib/src/profile.dart.
final class ProfileTests: XCTestCase {

    /// The device facts of `FakeDeviceInfo` in test/support/fakes.dart.
    private let fakeRaw = AFRawDeviceInfo(
        appId: "com.example.app", appVersion: "1.0.0", appBuild: "1", platform: "android",
        osVersion: "14", manufacturer: "Google", model: "Pixel", timezone: "Europe/London",
        utcOffsetMinutes: 0, locales: ["en-GB"], notificationAuthorization: "authorized",
        darkMode: false, textScale: 1.0)

    // MARK: - Ported from core_test.dart

    func testProfileHasTheM1Groups() {
        let p = AFProfile.build(fakeRaw, pushToken: nil, firstOpenAt: nil, sdkWrapper: "flutter")

        XCTAssertEqual(Set(p.keys),
                       ["app", "device", "locale", "notifications", "push", "environment"])
        let app = p["app"] as? [String: Any]
        XCTAssertEqual(app?["sdkWrapper"] as? String, "flutter")
        XCTAssertEqual(app?["appVersion"] as? String, "1.0.0")
        XCTAssertEqual(app?["sdkVersion"] as? String, "0.1.0")
        let device = p["device"] as? [String: Any]
        XCTAssertEqual(device?["platform"] as? String, "android")
        let locale = p["locale"] as? [String: Any]
        XCTAssertEqual(locale?["timezone"] as? String, "Europe/London")
        XCTAssertEqual(locale?["region"] as? String, "GB")
        let notifications = p["notifications"] as? [String: Any]
        XCTAssertEqual(notifications?["authorization"] as? String, "authorized")
        XCTAssertEqual(AFProfile.canonicalJSON(p["push"]), #"{"provider":"none"}"#)
        let environment = p["environment"] as? [String: Any]
        XCTAssertEqual(environment?["darkMode"] as? Bool, false)
    }

    func testProfileDeltaAndHashAreOrderIndependent() {
        XCTAssertEqual(AFProfile.hash(["a": ["x": 1, "y": 2]]),
                       AFProfile.hash(["a": ["y": 2, "x": 1]]))

        let delta = AFProfile.delta(previous: ["a": ["x": 1], "b": ["y": 1]],
                                    current: ["a": ["x": 1], "b": ["y": 2]])
        XCTAssertEqual(AFProfile.canonicalJSON(delta), #"{"b":{"y":2}}"#)

        XCTAssertTrue(AFProfile.delta(previous: ["a": ["x": 1]], current: ["a": ["x": 1]]).isEmpty)
    }

    // MARK: - Canonical JSON and hash

    func testCanonicalJSONSortsKeysAndWritesScalars() {
        let value: AFJSON = ["b": 1, "a": ["z": true, "y": "s", "x": 0.5], "c": [1, "two"]]
        XCTAssertEqual(AFProfile.canonicalJSON(value),
                       #"{"a":{"x":0.5,"y":"s","z":true},"b":1,"c":[1,"two"]}"#)
    }

    func testCanonicalJSONTellsBoolsFromNumbers() {
        let value: AFJSON = ["t": true, "f": false, "one": 1, "zero": 0]
        XCTAssertEqual(AFProfile.canonicalJSON(value),
                       #"{"f":false,"one":1,"t":true,"zero":0}"#)
        // NSNumber values, as JSONSerialization makes them.
        let decoded = try! JSONSerialization.jsonObject(
            with: Data(#"{"t":true,"n":1}"#.utf8)) as? [String: Any]
        XCTAssertEqual(AFProfile.canonicalJSON(decoded), #"{"n":1,"t":true}"#)
    }

    func testCanonicalJSONEscapesStringsLikeDart() {
        let value = "a\"b\\c\n\t\u{01}é/"
        XCTAssertEqual(AFProfile.canonicalJSON(value), #""a\"b\\c\n\t\u0001é/""#)
    }

    func testCanonicalJSONOfNullAndNil() {
        XCTAssertEqual(AFProfile.canonicalJSON(nil), "null")
        XCTAssertEqual(AFProfile.canonicalJSON(NSNull()), "null")
    }

    func testHashIsFNV1aOfTheCanonicalForm() {
        // FNV-1a 32 of the bytes "{}" and of the bytes {"a":"b"}, computed independently.
        XCTAssertEqual(AFProfile.hash([:]), "5465b825")
        XCTAssertEqual(AFProfile.hash(["a": "b"]), "c01368ca")
    }

    func testHashIsEightLowerCaseHexDigits() {
        let hash = AFProfile.hash(fakeProfile(version: "1.0.0"))
        XCTAssertEqual(hash.count, 8)
        XCTAssertTrue(hash.allSatisfy { "0123456789abcdef".contains($0) })
    }

    func testDeltaTreatsAMissingGroupAsDifferent() {
        let delta = AFProfile.delta(previous: [:], current: ["push": ["provider": "none"]])
        XCTAssertEqual(AFProfile.canonicalJSON(delta), #"{"push":{"provider":"none"}}"#)
    }

    // MARK: - Build rules

    func testEmptyValuesAndEmptyGroupsAreOmitted() {
        let p = AFProfile.build(AFRawDeviceInfo(appVersion: "", model: ""),
                                pushToken: nil, firstOpenAt: nil)

        XCTAssertEqual(Set(p.keys), ["app", "push"])
        XCTAssertEqual(AFProfile.canonicalJSON(p["app"]),
                       #"{"sdkVersion":"0.1.0","sdkWrapper":"ios"}"#)
    }

    func testAnEmptyRawGivesAppAndPushOnly() {
        let p = AFProfile.build(AFRawDeviceInfo(), pushToken: nil, firstOpenAt: nil)
        XCTAssertEqual(AFProfile.canonicalJSON(p),
                       #"{"app":{"sdkVersion":"0.1.0","sdkWrapper":"ios"},"push":{"provider":"none"}}"#)
    }

    func testPushTokenSelectsFCMAndEmptyTokenMeansNone() {
        let withToken = AFProfile.build(fakeRaw, pushToken: "tok-1", firstOpenAt: nil)
        XCTAssertEqual(AFProfile.canonicalJSON(withToken["push"]),
                       #"{"provider":"fcm","token":"tok-1"}"#)

        let emptyToken = AFProfile.build(fakeRaw, pushToken: "", firstOpenAt: nil)
        XCTAssertEqual(AFProfile.canonicalJSON(emptyToken["push"]), #"{"provider":"none"}"#)
    }

    func testFirstOpenAtGoesInTheAppGroup() {
        let p = AFProfile.build(fakeRaw, pushToken: nil, firstOpenAt: "2026-12-02T12:00:00.000Z")
        XCTAssertEqual((p["app"] as? [String: Any])?["firstOpenAt"] as? String,
                       "2026-12-02T12:00:00.000Z")
    }

    func testRegionIsTheLastSubtagWhenItIsTwoLetters() {
        func region(_ locales: [String]) -> String? {
            let p = AFProfile.build(AFRawDeviceInfo(locales: locales), pushToken: nil,
                                    firstOpenAt: nil)
            return (p["locale"] as? [String: Any])?["region"] as? String
        }
        XCTAssertEqual(region(["zh-Hant-tw"]), "TW")
        XCTAssertNil(region(["en"]))
        XCTAssertNil(region(["en-USA"]))
        // Dart split('-') keeps the empty head, so "-US" has the parts ["", "US"].
        XCTAssertEqual(region(["-US"]), "US")
    }

    func testLocaleGroupKeepsEveryLanguageInOrder() {
        let p = AFProfile.build(AFRawDeviceInfo(locales: ["fr-CA", "en-US"]), pushToken: nil,
                                firstOpenAt: nil)
        let locale = p["locale"] as? [String: Any]
        XCTAssertEqual(locale?["locale"] as? String, "fr-CA")
        XCTAssertEqual(locale?["languages"] as? [String], ["fr-CA", "en-US"])
        XCTAssertEqual(locale?["region"] as? String, "CA")
    }

    func testBuildUsesTheWrapperName() {
        let p = AFProfile.build(AFRawDeviceInfo(), pushToken: nil, firstOpenAt: nil)
        XCTAssertEqual((p["app"] as? [String: Any])?["sdkWrapper"] as? String, "ios")
    }

    // MARK: - Helpers

    private func fakeProfile(version: String) -> AFJSON {
        AFProfile.build(AFRawDeviceInfo(appVersion: version, platform: "ios"),
                        pushToken: nil, firstOpenAt: nil)
    }
}
