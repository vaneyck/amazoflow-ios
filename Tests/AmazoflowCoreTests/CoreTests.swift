import Foundation
import XCTest
@testable import AmazoflowCore

// Port of test/core_test.dart. Time is the harness clock (12:00 UTC), ids come from a counter,
// and flushes are joined with `engine.flush()`: nothing sleeps.

final class CoreTests: XCTestCase {
    // MARK: track and validation

    func testEventsGetMessageIdIsoUtcTsAndNoImplicitFlag() async throws {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        await h.core.track("CompleteLesson", properties: ["mode": "tap", "verses": 3])
        let items = await h.queued()
        XCTAssertEqual(items.count, 1)
        let e = try XCTUnwrap(items.first)
        XCTAssertEqual(e["kind"] as? String, "event")
        XCTAssertEqual(e["name"] as? String, "CompleteLesson")
        XCTAssertTrue((e["messageId"] as? String)?.hasPrefix("uuid") == true)
        XCTAssertEqual(e["ts"] as? String, "2026-12-02T12:00:00.000Z")
        XCTAssertEqual(coreJSON(e["properties"]), coreJSON(["mode": "tap", "verses": 3]))
        XCTAssertNil(e["implicit"])
    }

    func testInvalidEventsAreDroppedNeverThrown() async {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        await h.core.track("")
        await h.core.track(String(repeating: "x", count: 65))
        await h.core.track("ok64", properties: coreKeys(51))
        await h.core.track("obj", properties: ["d": Date()])
        await h.core.track("nan", properties: ["n": Double.nan])
        let none = await h.queued()
        XCTAssertTrue(none.isEmpty)
        await h.core.track(String(repeating: "x", count: 64), properties: coreKeys(50))
        let one = await h.queued()
        XCTAssertEqual(one.count, 1)
    }

    func testNestedJSONCompatibleValuesAreAccepted() async {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        await h.core.track("n", properties: ["a": [1, "b", NSNull(), true] as [Any],
                                             "m": ["x": 1.5] as [String: Any]])
        let count = await h.queued().count
        XCTAssertEqual(count, 1)
    }

    // MARK: identity

    func testIdentifyIsIdempotentForTheSameUserAndPersists() async {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        await h.core.identify("user-1", traits: ["email": "a@b.c", "name": "A", "other": "dropped"])
        await h.core.identify("user-1")
        let items = await h.queued()
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?["kind"] as? String, "identify")
        XCTAssertEqual(items.first?["userId"] as? String, "user-1")
        XCTAssertEqual(coreJSON(items.first?["traits"]), coreJSON(["email": "a@b.c", "name": "A"]))

        // A new process with the same state does not re-identify.
        let h2 = AFHarness(options: AFHarness.quiet, state: h.state)
        await h2.core.start()
        await h2.core.identify("user-1")
        let none = await h2.queued()
        XCTAssertTrue(none.isEmpty)
        await h2.core.identify("user-2")
        let changed = await h2.queued()
        XCTAssertEqual(changed.count, 1)
    }

    func testInvalidUserIdsAreDropped() async {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        await h.core.identify("")
        await h.core.identify("a/b")
        await h.core.identify(String(repeating: "x", count: 257))
        let items = await h.queued()
        XCTAssertTrue(items.isEmpty)
    }

    func testResetEnqueuesResetClearsTheUserAndAllowsIdentifyAgain() async {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        await h.core.identify("user-1")
        await h.core.reset()
        let cleared = await h.core.userId
        XCTAssertNil(cleared)
        await h.core.identify("user-1")
        let kinds = (await h.queued()).compactMap { $0["kind"] as? String }
        XCTAssertEqual(kinds, ["identify", "reset", "identify"])
    }

    func testResetWhileAnonymousEnqueuesNothing() async {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        await h.core.reset()
        let items = await h.queued()
        XCTAssertTrue(items.isEmpty)
    }

    func testInstallationIdIsStableAcrossRestarts() async {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        let h2 = AFHarness(options: AFHarness.quiet, state: h.state)
        await h2.core.start()
        let first = await h.core.installationId
        let second = await h2.core.installationId
        XCTAssertNotNil(first)
        XCTAssertEqual(second, first)
    }

    func testUserPropertiesAreValidated() async {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        await h.core.setUserProperties(["plan": "pro", "n": 3, "b": true])
        await h.core.setUserProperties(["nested": ["a": 1] as [String: Any]])
        await h.core.setUserProperties([:])
        let items = await h.queued()
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?["kind"] as? String, "user_properties")
        XCTAssertEqual(coreJSON(items.first?["properties"]),
                       coreJSON(["plan": "pro", "n": 3, "b": true]))
    }

    // MARK: flush triggers

    func testBatchSizeTriggersAFlush() async {
        let h = AFHarness(options: AFHarness.quiet.withBatchSize(3))
        await h.core.start()
        await h.core.track("a")
        await h.core.track("b")
        XCTAssertTrue(h.transport.requests.isEmpty)
        await h.core.track("c")
        await h.core.engine.flush() // joins the in-flight flush
        XCTAssertEqual(h.transport.batches.count, 1)
        let remaining = await h.outbox.count()
        XCTAssertEqual(remaining, 0)
    }

    func testExplicitFlushRegistersTheDeviceFirstThenSendsTheBatch() async {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        await h.core.track("a")
        await h.core.flush()
        XCTAssertEqual(h.transport.requests.map { $0.path },
                       ["/api/sdk/v1/devices", "/api/sdk/v1/batch"])
        await h.core.track("b")
        await h.core.flush()
        XCTAssertEqual(h.transport.devices.count, 1) // only once
    }

    func testGoingToTheBackgroundFlushes() async {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        await h.core.track("a")
        await h.core.onBackground()
        await h.core.engine.flush()
        XCTAssertEqual(h.transport.batches.count, 1)
    }

    func testThePeriodicFlushIsScheduledThroughTheTimerFactoryAtTheFlushInterval() async {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        let scheduled = h.timers.live.map { $0.delay }
        XCTAssertEqual(scheduled, [3600])
    }

    func testDisposeCancelsThePeriodicFlush() async {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        await h.core.dispose()
        XCTAssertTrue(h.timers.live.isEmpty)
    }

    // MARK: push token and profile

    func testProfileHasTheM1Groups() async throws {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        await h.core.flush()
        let device = try XCTUnwrap(h.transport.devices.first)
        let p = try XCTUnwrap(device.json?["profile"] as? AFJSON)
        for key in ["app", "device", "locale", "notifications", "push", "environment"] {
            XCTAssertNotNil(p[key], key)
        }
        let app = p["app"] as? AFJSON
        XCTAssertEqual(app?["sdkWrapper"] as? String, "flutter")
        XCTAssertEqual(app?["appVersion"] as? String, "1.0.0")
        XCTAssertEqual((p["device"] as? AFJSON)?["platform"] as? String, "android")
        XCTAssertEqual((p["locale"] as? AFJSON)?["timezone"] as? String, "Europe/London")
        XCTAssertEqual((p["locale"] as? AFJSON)?["region"] as? String, "GB")
        XCTAssertEqual((p["notifications"] as? AFJSON)?["authorization"] as? String, "authorized")
        XCTAssertEqual(coreJSON(p["push"]), coreJSON(["provider": "none"]))
        XCTAssertEqual((p["environment"] as? AFJSON)?["darkMode"] as? Bool, false)
    }

    func testChangesAreSentAsProfileItemsWithOnlyTheChangedGroups() async {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        await h.core.flush()
        await h.core.setPushToken("tok-1")
        h.info.info = AFRawDeviceInfo(
            appId: "com.example.app", appVersion: "1.0.0", appBuild: "1", platform: "android",
            osVersion: "14", manufacturer: "Google", model: "Pixel", timezone: "Europe/London",
            utcOffsetMinutes: 0, locales: ["en-GB"], notificationAuthorization: "denied",
            darkMode: false, textScale: 1.0)
        _ = await h.core.profile // ensure initialised
        await h.core.profile.refresh()
        let items = (await h.queued()).filter { ($0["kind"] as? String) == "profile" }
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(coreJSON(items[0]["set"]),
                       coreJSON(["push": ["provider": "fcm", "token": "tok-1"]]))
        XCTAssertEqual(coreJSON(items[1]["set"]),
                       coreJSON(["notifications": ["authorization": "denied"]]))
    }

    func testAppResumeReReadsTheProfile() async throws {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        await h.core.flush()
        h.transport.responder = { _, _ in throw URLError(.notConnectedToInternet) }
        await h.core.onBackground()
        h.info.info = AFRawDeviceInfo(
            appId: "com.example.app", appVersion: "1.0.0", appBuild: "1", platform: "android",
            osVersion: "14", manufacturer: "Google", model: "Pixel", timezone: "Asia/Tokyo",
            utcOffsetMinutes: 540, locales: ["en-GB"], notificationAuthorization: "authorized",
            darkMode: false, textScale: 1.0)
        await h.core.onForeground()
        let items = (await h.queued()).filter { ($0["kind"] as? String) == "profile" }
        XCTAssertEqual(items.count, 1)
        let set = try XCTUnwrap(items.first?["set"] as? AFJSON)
        XCTAssertEqual(Array(set.keys), ["locale"])
    }

    func testUnchangedHashSkipsDevicesOnTheNextLaunch() async {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        await h.core.flush()
        let h2 = AFHarness(options: AFHarness.quiet, state: h.state)
        await h2.core.start()
        await h2.core.track("x")
        await h2.core.flush()
        XCTAssertTrue(h2.transport.devices.isEmpty)
        XCTAssertEqual(h2.transport.batches.count, 1)
    }

    func testAChangedHashRegistersAgainOnTheNextLaunch() async {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        await h.core.flush()
        let changed = FakeDeviceInfo(AFRawDeviceInfo(appId: "com.example.app", appVersion: "2.0.0",
                                                     platform: "android"))
        let h2 = AFHarness(options: AFHarness.quiet, info: changed, state: h.state)
        await h2.core.start()
        await h2.core.flush()
        XCTAssertEqual(h2.transport.devices.count, 1)
    }

    func testProfileDeltaAndHashAreOrderIndependent() {
        XCTAssertEqual(AFProfile.hash(["a": ["x": 1, "y": 2] as AFJSON]),
                       AFProfile.hash(["a": ["y": 2, "x": 1] as AFJSON]))
        let delta = AFProfile.delta(previous: ["a": ["x": 1] as AFJSON, "b": ["y": 1] as AFJSON],
                                    current: ["a": ["x": 1] as AFJSON, "b": ["y": 2] as AFJSON])
        XCTAssertEqual(coreJSON(delta), coreJSON(["b": ["y": 2]]))
        XCTAssertTrue(AFProfile.delta(previous: ["a": ["x": 1] as AFJSON],
                                      current: ["a": ["x": 1] as AFJSON]).isEmpty)
    }

    // MARK: autocapture

    func testFirstLaunchQueuesAppInstalledAppOpenSessionStartAllImplicit() async {
        let h = AFHarness()
        await h.core.start()
        let names = await h.queuedNames()
        XCTAssertEqual(names, ["app_installed", "app_open", "session_start"])
        for e in await h.queued() {
            XCTAssertEqual(e["implicit"] as? Bool, true)
        }
        let session = await h.core.sessionId
        XCTAssertNotNil(session)
    }

    func testSecondLaunchWithTheSameVersionHasNoAppInstalled() async {
        let h = AFHarness()
        await h.core.start()
        let h2 = AFHarness(state: h.state)
        await h2.core.start()
        let names = await h2.queuedNames()
        XCTAssertFalse(names.contains("app_installed"))
        XCTAssertTrue(names.contains("app_open"))
    }

    func testVersionChangeQueuesAppUpdatedFromAndTo() async throws {
        let h = AFHarness()
        await h.core.start()
        let changed = FakeDeviceInfo(AFRawDeviceInfo(appId: "a", appVersion: "1.1.0", appBuild: "2",
                                                     platform: "android"))
        let h2 = AFHarness(info: changed, state: h.state)
        await h2.core.start()
        let all = await h2.queued()
        let updated = try XCTUnwrap(all.first { $0["name"] as? String == "app_updated" })
        XCTAssertEqual(coreJSON(updated["properties"]),
                       coreJSON(["from": "1.0.0+1", "to": "1.1.0+2"]))
    }

    func testShortBackgroundKeepsTheSessionLongOneEndsIt() async throws {
        let h = AFHarness()
        await h.core.start()
        let first = await h.core.sessionId
        let base = (await h.queued()).count
        // onBackground starts an unawaited flush; offline keeps it from draining the outbox
        // while the test is reading it.
        h.transport.responder = { _, _ in throw URLError(.notConnectedToInternet) }

        await h.core.onBackground()
        h.advance(300)
        await h.core.onForeground()
        let kept = await h.core.sessionId
        XCTAssertEqual(kept, first)
        let afterKeep = Array((await h.queuedNames()).dropFirst(3))
        XCTAssertEqual(afterKeep, ["app_open"])

        await h.core.onBackground()
        h.advance(31 * 60)
        await h.core.onForeground()
        let renewed = await h.core.sessionId
        XCTAssertNotEqual(renewed, first)
        let names = Array((await h.queuedNames()).dropFirst(3))
        XCTAssertEqual(names, ["app_open", "session_end", "app_open", "session_start"])
        let all = await h.queued()
        let end = try XCTUnwrap(all.first { $0["name"] as? String == "session_end" })
        XCTAssertEqual((end["properties"] as? AFJSON)?["durationSec"] as? Int, 300)
        XCTAssertEqual(end["ts"] as? String, "2026-12-02T12:05:00.000Z")
        XCTAssertEqual(end["sessionId"] as? String, first)
        XCTAssertEqual(base, 3)
    }

    func testASessionLeftBehindByAKilledAppEndsOnTheNextLaunch() async {
        let h = AFHarness()
        await h.core.start()
        h.advance(120)
        await h.core.onBackground()
        let h2 = AFHarness(state: h.state, start: h.clock.now.addingTimeInterval(2 * 3600))
        await h2.core.start()
        let names = await h2.queuedNames()
        XCTAssertEqual(names, ["session_end", "app_open", "session_start"])
    }

    func testLifecycleAutocaptureCanBeSwitchedOff() async {
        let h = AFHarness(options: AmazoflowOptions(autocaptureLifecycle: false))
        await h.core.start()
        let items = await h.queued()
        XCTAssertTrue(items.isEmpty)
        let session = await h.core.sessionId
        XCTAssertNil(session)
    }

    func testScreenViewCarriesTheRouteAndRespectsTheToggle() async {
        let h = AFHarness()
        await h.core.start()
        await h.core.screenView("/lesson")
        let e = (await h.queued()).last
        XCTAssertEqual(e?["name"] as? String, "screen_view")
        XCTAssertEqual(coreJSON(e?["properties"]), coreJSON(["route": "/lesson"]))
        XCTAssertEqual(e?["implicit"] as? Bool, true)
        XCTAssertEqual(e?["screen"] as? String, "/lesson")
        let session = await h.core.sessionId
        XCTAssertEqual(e?["sessionId"] as? String, session)

        let off = AFHarness(options: AmazoflowOptions(autocaptureScreens: false))
        await off.core.start()
        await off.core.screenView("/x")
        let names = await off.queuedNames()
        XCTAssertFalse(names.contains("screen_view"))
    }

    func testEventsAfterAScreenViewCarryTheScreen() async {
        let h = AFHarness()
        await h.core.start()
        await h.core.screenView("/home")
        await h.core.track("Tap")
        let last = (await h.queued()).last
        XCTAssertEqual(last?["screen"] as? String, "/home")
    }

    func testNeverThrowsToTheHostWhenTheStoreFails() async {
        let h = AFHarness(options: AFHarness.quiet)
        await h.core.start()
        // A property the JSON store cannot hold: the call is dropped, not thrown.
        await h.core.track("x", properties: ["bad": NSObject()])
        let items = await h.queued()
        XCTAssertTrue(items.isEmpty)
    }
}

extension AmazoflowOptions {
    /// A copy of these options with another batch size (test convenience).
    func withBatchSize(_ size: Int) -> AmazoflowOptions {
        var copy = self
        copy.batchSize = size
        return copy
    }
}
