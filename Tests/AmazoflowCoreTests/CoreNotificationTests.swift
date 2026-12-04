import Foundation
import XCTest
@testable import AmazoflowCore

// Port of the core-dependent groups of test/notifications_test.dart ("core drain" and "runtime").
// The MethodChannel group and the parser-only test are not here: the first is platform glue, the
// second is covered by NotificationEventsTests. Nothing sleeps: drains are joined with
// `engine.flush()`, and the runtime is initialized with an explicit await.

private let nid = "n_abcdefghijklmnopqrst"
private let nid2 = "n_abcdefghijklmnopqrsu"
private let quiet = AFHarness.quiet

final class CoreNotificationTests: XCTestCase {
    /// Receipts already sent plus those still queued. A drain may flush, so both are counted.
    private func receipts(_ h: AFHarness) async -> [AFJSON] {
        await h.core.engine.flush() // joins any flush the drain started
        let sent = h.transport.batches.flatMap { $0.items }.filter {
            ($0["kind"] as? String) == "receipt"
        }
        let queued = (await h.queued()).filter { ($0["kind"] as? String) == "receipt" }
        return sent + queued
    }

    private func messageId(_ core: AFCore, _ nid: String, _ type: String,
                           _ actionId: String? = nil) async throws -> String {
        let known = await core.installationId
        let installId = try XCTUnwrap(known)
        return try AFUUID.receiptMessageId(nid: nid, installationId: installId, type: type,
                                           actionId: actionId)
    }

    // MARK: core drain

    func testStartDrainsQueuesReceiptAndEmitsTheOpenAsLaunchOpen() async throws {
        let pending = FakePendingEvents()
        pending.store = [coreAndroidPending(nid, ts: "2026-12-02T11:59:00.000Z",
                                            dl: "https://x.test/a")]
        let h = AFHarness(options: quiet, pending: pending)
        let opens = CoreRecorder<AFNotificationOpen>()
        _ = h.core.addOpenedHandler { opens.append($0) }

        await h.core.start()

        XCTAssertTrue(pending.store.isEmpty)
        let found = await receipts(h)
        XCTAssertEqual(found.count, 1)
        let r = try XCTUnwrap(found.first)
        let expectedId = try await messageId(h.core, nid, "opened")
        XCTAssertEqual(r["messageId"] as? String, expectedId)
        XCTAssertEqual(r["kind"] as? String, "receipt")
        XCTAssertEqual(r["type"] as? String, "opened")
        XCTAssertEqual(r["origin"] as? String, "push")
        XCTAssertEqual(r["nid"] as? String, nid)
        XCTAssertEqual(r["ts"] as? String, "2026-12-02T11:59:00.000Z")
        XCTAssertNil(r["actionId"], "no actionId on an open")
        XCTAssertNil(r["dl"], "receipts carry no link")

        let emitted = opens.items
        XCTAssertEqual(emitted.count, 1)
        XCTAssertEqual(emitted.first?.nid, nid)
        XCTAssertEqual(emitted.first?.type, "opened")
        XCTAssertEqual(emitted.first?.deepLink, "https://x.test/a")
        let launch = await h.core.launchOpen
        XCTAssertEqual(launch?.nid, nid)
    }

    func testResumeDrainsAgainReceiptQueuedAndOpenEmitted() async throws {
        let pending = FakePendingEvents()
        let h = AFHarness(options: quiet, pending: pending)
        await h.core.start()
        let opens = CoreRecorder<AFNotificationOpen>()
        _ = h.core.addOpenedHandler { opens.append($0) }
        let initialLaunch = await h.core.launchOpen
        XCTAssertNil(initialLaunch)

        pending.store = [coreIOSPending(nid, "opened")]
        await h.core.onForeground()

        let receiptId = try await messageId(h.core, nid, "opened")
        let found = (await receipts(h)).first?["messageId"] as? String
        XCTAssertEqual(found, receiptId)
        XCTAssertEqual(opens.items.map { $0.nid }, [nid])
        let launch = await h.core.launchOpen
        XCTAssertNil(launch, "a resume is not a launch")
    }

    func testDuplicatesCollapseByMessageIdWithinAndAcrossDrains() async {
        let pending = FakePendingEvents()
        pending.store = [
            coreIOSPending(nid, "opened"),
            coreIOSPending(nid, "opened", atMs: 1_796_212_900_000),
            coreAndroidPending(nid),
        ]
        let h = AFHarness(options: quiet, pending: pending)
        let opens = CoreRecorder<AFNotificationOpen>()
        _ = h.core.addOpenedHandler { opens.append($0) }
        await h.core.start()
        let first = await receipts(h)
        XCTAssertEqual(first.count, 1)

        // The same open again, after a drain (for example a second resume).
        pending.store = [coreIOSPending(nid, "opened")]
        await h.core.onForeground()

        let second = await receipts(h)
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(opens.items.count, 1)
    }

    func testAnActionTapIsItsOwnReceiptAndOpenDismissalsAreReceiptsOnly() async throws {
        let pending = FakePendingEvents()
        pending.store = [
            coreIOSPending(nid, "action_tapped", actionId: "reply"),
            coreIOSPending(nid, "action_tapped", actionId: "snooze"),
            coreIOSPending(nid2, "dismissed"),
        ]
        let h = AFHarness(options: quiet, pending: pending)
        let opens = CoreRecorder<AFNotificationOpen>()
        _ = h.core.addOpenedHandler { opens.append($0) }
        await h.core.start()

        let rs = await receipts(h)
        let expectedIds = [
            try await messageId(h.core, nid, "action_tapped", "reply"),
            try await messageId(h.core, nid, "action_tapped", "snooze"),
            try await messageId(h.core, nid2, "dismissed"),
        ]
        XCTAssertEqual(rs.compactMap { $0["messageId"] as? String }, expectedIds)
        XCTAssertEqual(rs[0]["actionId"] as? String, "reply")
        XCTAssertNil(rs[2]["actionId"])
        XCTAssertEqual(opens.items.map { "\($0.type):\($0.actionId ?? "null")" },
                       ["action_tapped:reply", "action_tapped:snooze"])
    }

    func testIOSShapeMsTimestampAndMetadataTextBecomeAReceiptWithAnObjectM() async throws {
        let pending = FakePendingEvents()
        pending.store = [coreIOSPending(nid, "opened", atMs: 1_796_212_800_500,
                                        m: ["campaign": "spring", "n": 2])]
        let h = AFHarness(options: quiet, pending: pending)
        await h.core.start()

        let all = await receipts(h)
        let r = try XCTUnwrap(all.first)
        XCTAssertEqual(r["ts"] as? String, "2026-12-02T12:00:00.500Z")
        XCTAssertEqual(coreJSON(r["m"]), coreJSON(["campaign": "spring", "n": 2]))
        let launchNow = await h.core.launchOpen
        let open = try XCTUnwrap(launchNow)
        XCTAssertEqual(coreJSON(open.metadata), coreJSON(["campaign": "spring", "n": 2]))
    }

    func testMalformedEventsAreDroppedWithoutFailingTheDrain() async {
        let pending = FakePendingEvents()
        pending.store = [
            ["type": "opened", "nid": "not-a-nid", "at": 1.0],
            ["type": "exploded", "nid": nid],
            ["type": "action_tapped", "nid": nid],
            ["nid": nid2, "ts": "garbage"],
        ]
        let h = AFHarness(options: quiet, pending: pending)
        await h.core.start()

        // The last one has no usable time; it falls back to the clock and is kept.
        let rs = await receipts(h)
        XCTAssertEqual(rs.compactMap { $0["nid"] as? String }, [nid2])
        XCTAssertEqual(rs.first?["ts"] as? String, "2026-12-02T12:00:00.000Z")
    }

    func testAFailingDrainNeverThrowsToTheHostAndLeavesStateUsable() async {
        // The native side cannot fail through this seam, so the failure is a drain that cannot
        // build a receipt id: an installation id with `|` in it (receiptMessageId rejects it).
        let state = AFMemoryStateStore(initial: ["installationId": "ab|cdefgh"])
        let pending = FakePendingEvents()
        pending.store = [coreIOSPending(nid, "opened")]
        let h = AFHarness(options: quiet, state: state, pending: pending)
        await h.core.start()
        await h.core.track("still works")
        let names = await h.queuedNames()
        XCTAssertEqual(names, ["still works"])
        let launch = await h.core.launchOpen
        XCTAssertNil(launch)
    }

    func testAFailingPendingSourceDrainsNothingAndTheCoreKeepsWorking() async {
        // A source that answers only garbage (it can never throw): nothing is queued or opened.
        let pending = FakePendingEvents()
        pending.store = [["type": 7, "nid": nid]]
        let h = AFHarness(options: quiet, pending: pending)
        await h.core.start()
        await h.core.track("still works")
        let queuedNow = await h.queued()
        XCTAssertEqual(queuedNow.count, 1)
        let launch = await h.core.launchOpen
        XCTAssertNil(launch)
    }

    func testWithoutAPendingSourceNothingIsDrained() async {
        let h = AFHarness(options: quiet)
        await h.core.start()
        await h.core.onForeground()
        let count = await h.outbox.count()
        XCTAssertEqual(count, 0)
    }

    func testOpenedStreamsDeliverEveryLaterOpenToEachSubscriber() async throws {
        let pending = FakePendingEvents()
        pending.store = [coreIOSPending(nid, "opened")]
        let h = AFHarness(options: quiet, pending: pending)
        let first = h.core.openedStream()
        let second = h.core.openedStream()
        await h.core.start()
        await h.core.dispose()

        var one = first.makeAsyncIterator()
        var two = second.makeAsyncIterator()
        let a = await one.next()
        let b = await two.next()
        XCTAssertEqual(a?.nid, nid)
        XCTAssertEqual(b?.nid, nid)
        let ended = await one.next()
        XCTAssertNil(ended, "the stream ends on dispose")
    }

    // MARK: runtime

    func testGetInitialOpenReturnsTheLaunchOpenOnce() async throws {
        let pending = FakePendingEvents()
        pending.store = [coreIOSPending(nid, "opened")]
        let h = AFHarness(options: quiet, pending: pending)
        let rt = AFRuntime()
        await coreInitialize(rt, h, screens: false)

        let first = await rt.getInitialOpen()
        XCTAssertEqual(first?.nid, nid)
        XCTAssertEqual(first?.type, "opened")
        let second = await rt.getInitialOpen()
        XCTAssertNil(second)
        await rt.shutdown()
    }

    func testGetInitialOpenCalledBeforeInitializeWaitsForTheStartDrain() async {
        let pending = FakePendingEvents()
        pending.store = [coreAndroidPending(nid2)]
        let h = AFHarness(options: quiet, pending: pending)
        let rt = AFRuntime()
        let early = Task { await rt.getInitialOpen() }

        XCTAssertEqual(pending.drains, 0, "no drain before initialize")

        await coreInitialize(rt, h, screens: false)
        let got = await early.value
        XCTAssertEqual(got?.nid, nid2)
        let again = await rt.getInitialOpen()
        XCTAssertNil(again)
        await rt.shutdown()
    }

    func testOnOpenedSubscribedBeforeInitializeGetsTheLaunchOpenAndLaterResumes() async {
        let pending = FakePendingEvents()
        pending.store = [coreIOSPending(nid, "opened")]
        let h = AFHarness(options: quiet, pending: pending)
        let rt = AFRuntime()
        let seen = CoreRecorder<String>()
        let sub = rt.addOpenedHandler { seen.append($0.nid) }

        await coreInitialize(rt, h, screens: false)
        XCTAssertEqual(seen.items, [nid])

        pending.store = [coreIOSPending(nid2, "action_tapped", actionId: "go")]
        await h.core.onForeground()
        XCTAssertEqual(seen.items, [nid, nid2])

        sub.cancel()
        await rt.shutdown()
    }

    func testNoLaunchOpenGivesNilAndADisabledSDKAlsoAnswersNil() async {
        let h = AFHarness(options: quiet, pending: FakePendingEvents())
        let rt = AFRuntime()
        await coreInitialize(rt, h, screens: false)
        let none = await rt.getInitialOpen()
        XCTAssertNil(none)
        await rt.shutdown()

        let rt2 = AFRuntime()
        await coreInitialize(rt2, AFHarness(options: quiet), enabled: false, screens: false)
        let disabled = await rt2.getInitialOpen()
        XCTAssertNil(disabled)
    }
}
