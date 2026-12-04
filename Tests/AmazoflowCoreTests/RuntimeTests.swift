import Foundation
import XCTest
@testable import AmazoflowCore

// Port of test/runtime_test.dart. The navigator observer is platform glue, so the screen view that
// the Dart test pushes through it is passed to `screenView` directly. Queued timestamps come from
// the fake clock, so nothing sleeps.

private struct RuntimeBoom: Error {}

final class RuntimeTests: XCTestCase {
    func testCallsBeforeInitializeAreQueuedAndReplayedInOrder() async {
        let h = AFHarness(options: AmazoflowOptions(autocaptureLifecycle: false))
        let rt = AFRuntime()
        await rt.identify("user-1", traits: ["email": "a@b.c"])
        await rt.track("First")
        await rt.setUserProperties(["plan": "pro"])
        await rt.screenView("/early")
        await rt.track("Second")
        let early = await rt.installationId
        XCTAssertNil(early)
        let beforeCount = await h.outbox.count()
        XCTAssertEqual(beforeCount, 0)

        await coreInitialize(rt, h)
        let items = await h.queued()
        let kinds = items.map { item -> String in
            (item["kind"] as? String) == "event" ? (item["name"] as? String ?? "") : (item["kind"] as? String ?? "")
        }
        XCTAssertEqual(kinds, ["identify", "First", "user_properties", "screen_view", "Second"])
        let installId = await rt.installationId
        let coreId = await h.core.installationId
        XCTAssertEqual(installId, coreId)
        await rt.shutdown()
    }

    func testQueuedItemsKeepTheTimestampOfTheCall() async {
        let h = AFHarness(options: AmazoflowOptions(autocaptureLifecycle: false))
        let rt = AFRuntime(clock: h.clock.clock)
        let callTime = h.clock.now
        await rt.track("Early")
        h.advance(0.020) // time passes before initialize; the item keeps the call's time
        await coreInitialize(rt, h)
        let items = await h.queued()
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?["ts"] as? String, AFISO8601.string(callTime))
        XCTAssertNotEqual(items.first?["ts"] as? String,
                          AFISO8601.string(callTime.addingTimeInterval(0.020)))
        await rt.shutdown()
    }

    func testDisabledSDKIgnoresEverything() async {
        let h = AFHarness()
        let rt = AFRuntime()
        await rt.track("Early")
        await coreInitialize(rt, h, enabled: false)
        await rt.track("Late")
        await rt.identify("u")
        await rt.flush()
        let count = await h.outbox.count()
        XCTAssertEqual(count, 0)
        let id = await rt.installationId
        XCTAssertNil(id)
    }

    func testInitializeTwiceIsIgnoredAndAFailingFactoryDoesNotThrow() async {
        let h = AFHarness(options: AmazoflowOptions(autocaptureLifecycle: false))
        let rt = AFRuntime()
        await coreInitialize(rt, h)
        await coreInitialize(rt, h)
        await rt.shutdown()

        let rt2 = AFRuntime()
        await rt2.initialize(
            publishableKey: "k",
            coreFactory: { _, _ in throw RuntimeBoom() })
        await rt2.track("still fine")
        let id = await rt2.installationId
        XCTAssertNil(id)
    }

    func testFacadeMethodsNeverThrowEvenWithGarbageInput() async {
        let h = AFHarness(options: AmazoflowOptions(autocaptureLifecycle: false))
        let rt = AFRuntime()
        await coreInitialize(rt, h)
        await rt.track("", properties: ["a": NSObject()])
        await rt.identify("")
        await rt.setPushToken(nil)
        await rt.flush()
        await rt.shutdown()
    }
}
