import Foundation
import XCTest
@testable import AmazoflowCore

// Port of the "SyncEngine" group in test/sync_client_test.dart. Time comes from AFFakeClock and
// retry timers from AFFakeTimers, so nothing sleeps: a timer runs only when a test fires it.

/// Settable clock shared by the outbox, the engine and the client.
final class AFFakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        current = start
    }

    var now: Date {
        get { locked { current } }
        set { locked { current = newValue } }
    }

    var clock: AFClock {
        return { self.now }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// Records scheduled timers. A test fires one by calling its `fire`; cancelled timers are marked.
final class AFFakeTimers: AFTimerFactory, @unchecked Sendable {
    final class Entry: AFCancellable {
        let delay: TimeInterval
        let fire: @Sendable () -> Void
        private let lock = NSLock()
        private var wasCancelled = false

        init(delay: TimeInterval, fire: @escaping @Sendable () -> Void) {
            self.delay = delay
            self.fire = fire
        }

        var cancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return wasCancelled
        }

        func cancel() {
            lock.lock()
            wasCancelled = true
            lock.unlock()
        }
    }

    private let lock = NSLock()
    private var entries: [Entry] = []

    func schedule(after seconds: TimeInterval,
                  _ fire: @escaping @Sendable () -> Void) -> AFCancellable {
        let entry = Entry(delay: seconds, fire: fire)
        lock.lock()
        entries.append(entry)
        lock.unlock()
        return entry
    }

    /// Delays of every timer scheduled so far, cancelled or not.
    var delays: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return entries.map { $0.delay }
    }

    /// Timers that were scheduled and not cancelled.
    var live: [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries.filter { !$0.cancelled }
    }
}

/// Holds a flag that a registration closure sets, for use from the engine's task.
final class AFFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false

    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return on }
        set { lock.lock(); defer { lock.unlock() }; on = newValue }
    }
}

/// Message id as the Dart tests build it: `msg` followed by the index padded to five digits.
func afTestMessageId(_ index: Int) -> String {
    let digits = String(index)
    return "msg" + String(repeating: "0", count: max(0, 5 - digits.count)) + digits
}

final class SyncEngineTests: XCTestCase {
    private func seed(_ outbox: AFOutboxStore, _ count: Int) async {
        for index in 0..<count {
            await outbox.add(afTestItem(afTestMessageId(index)))
        }
    }

    private func messageIds(_ outbox: AFOutboxStore) async -> [String] {
        await outbox.peek(10).compactMap { $0["messageId"] as? String }
    }

    private func makeEngine(_ outbox: AFOutboxStore, _ transport: AFFakeTransport,
                            clock: AFFakeClock, timers: AFFakeTimers, batchSize: Int = 50,
                            register: (() async -> AFSendResult)? = nil) -> AFSyncEngine {
        let random = AFTestRandom(seed: 3)
        return AFSyncEngine(outbox: outbox,
                            api: afTestClient(transport, clock: clock.clock),
                            batchSize: batchSize,
                            ensureRegistered: register,
                            backoff: AFBackoff(randomUnit: { random.next() }),
                            clock: clock.clock,
                            log: AFLog(),
                            timerFactory: timers)
    }

    /// Polls until the outbox holds `expected` items, or gives up after two seconds.
    private func waitForCount(_ outbox: AFOutboxStore, _ expected: Int) async {
        for _ in 0..<200 {
            if await outbox.count() == expected { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func newFixtures() -> (AFMemoryOutboxStore, AFFakeClock, AFFakeTimers) {
        let clock = AFFakeClock(afTestNow)
        return (AFMemoryOutboxStore(clock: clock.clock), clock, AFFakeTimers())
    }

    func testOkDuplicateAndRejectedItemsAreDeletedAndRetryItemsStay() async {
        let (outbox, clock, timers) = newFixtures()
        await seed(outbox, 4)
        let transport = AFFakeTransport { _, _ in
            afTestJSONResponse(["results": [
                ["i": 0, "status": "ok"],
                ["i": 1, "status": "duplicate"],
                ["i": 2, "status": "rejected", "code": "invalid"],
                ["i": 3, "status": "retry"],
            ]])
        }
        let engine = makeEngine(outbox, transport, clock: clock, timers: timers)
        await engine.flush()
        let remaining = await messageIds(outbox)
        XCTAssertEqual(remaining, ["msg00003"])
        XCTAssertEqual(timers.delays.count, 1) // a retry was scheduled
        engine.dispose()
    }

    func testSendsInBatchSizeChunksUntilEmpty() async {
        let (outbox, clock, timers) = newFixtures()
        await seed(outbox, 5)
        let transport = AFFakeTransport()
        let engine = makeEngine(outbox, transport, clock: clock, timers: timers, batchSize: 2)
        await engine.flush()
        XCTAssertEqual(transport.batches.map { $0.items.count }, [2, 2, 1])
        let remaining = await outbox.count()
        XCTAssertEqual(remaining, 0)
        engine.dispose()
    }

    func testServerErrorKeepsItemsAndBacksOffUntilLaterSuccess() async {
        let (outbox, clock, timers) = newFixtures()
        await seed(outbox, 2)
        var fail = true
        let transport = AFFakeTransport { request, index in
            if fail { return AFHTTPResponse(status: 503, body: Data("boom".utf8)) }
            return try AFFakeTransport.defaultResponder(request, index)
        }
        let engine = makeEngine(outbox, transport, clock: clock, timers: timers)
        await engine.flush()
        let kept = await outbox.count()
        XCTAssertEqual(kept, 2)
        XCTAssertTrue(engine.inBackoff)
        let delay = engine.lastBackoff ?? -1
        XCTAssertTrue((0.5...1.0).contains(delay), "delay was \(delay)")

        // Non-forced flushes respect the backoff.
        await engine.flush()
        XCTAssertEqual(transport.batches.count, 1)

        fail = false
        await engine.flush(force: true)
        let after = await outbox.count()
        XCTAssertEqual(after, 0)
        XCTAssertFalse(engine.inBackoff)
        engine.dispose()
    }

    func testRetryTimerFlushesOnceTheBackoffHasPassed() async {
        let (outbox, clock, timers) = newFixtures()
        await seed(outbox, 2)
        var fail = true
        let transport = AFFakeTransport { request, index in
            if fail { return AFHTTPResponse(status: 500) }
            return try AFFakeTransport.defaultResponder(request, index)
        }
        let engine = makeEngine(outbox, transport, clock: clock, timers: timers)
        await engine.flush()
        XCTAssertEqual(timers.live.count, 1)

        fail = false
        clock.now = clock.now.addingTimeInterval(2) // past the first backoff (at most 1 s)
        timers.live.first?.fire()
        await waitForCount(outbox, 0)
        let remaining = await outbox.count()
        XCTAssertEqual(remaining, 0)
        XCTAssertFalse(engine.inBackoff)
        engine.dispose()
    }

    func testRetryAfterOnTooManyRequestsIsHonoured() async {
        let (outbox, clock, timers) = newFixtures()
        await seed(outbox, 1)
        let transport = AFFakeTransport { _, _ in
            afTestJSONResponse(["error": "slow"], status: 429, headers: ["retry-after": "120"])
        }
        let engine = makeEngine(outbox, transport, clock: clock, timers: timers)
        await engine.flush()
        XCTAssertEqual(engine.lastBackoff, 120)
        let kept = await outbox.count()
        XCTAssertEqual(kept, 1)
        engine.dispose()
    }

    func testUnauthorizedPausesTheEngineAndKeepsItems() async {
        let (outbox, clock, timers) = newFixtures()
        await seed(outbox, 2)
        let transport = AFFakeTransport { _, _ in
            afTestJSONResponse(["error": "bad key"], status: 401)
        }
        let engine = makeEngine(outbox, transport, clock: clock, timers: timers)
        await engine.flush()
        XCTAssertTrue(engine.paused)
        await engine.flush(force: true)
        XCTAssertEqual(transport.batches.count, 1) // nothing more is sent
        let kept = await outbox.count()
        XCTAssertEqual(kept, 2)
        engine.dispose()
    }

    func testTooLargeHalvesTheBatchAndDropsASingleRefusedItem() async {
        let (outbox, clock, timers) = newFixtures()
        await seed(outbox, 3)
        let transport = AFFakeTransport { request, index in
            if request.items.count > 1 {
                return afTestJSONResponse(["error": "big"], status: 413)
            }
            return try AFFakeTransport.defaultResponder(request, index)
        }
        let engine = makeEngine(outbox, transport, clock: clock, timers: timers)
        await engine.flush()
        XCTAssertEqual(engine.currentBatchSize, 1)
        let remaining = await outbox.count()
        XCTAssertEqual(remaining, 0)
        engine.dispose()
    }

    func testAlwaysRefusedItemsAreDroppedOneByOne() async {
        let (outbox, clock, timers) = newFixtures()
        await seed(outbox, 2)
        let transport = AFFakeTransport { _, _ in
            afTestJSONResponse(["error": "big"], status: 413)
        }
        let engine = makeEngine(outbox, transport, clock: clock, timers: timers)
        await engine.flush()
        XCTAssertEqual(engine.currentBatchSize, 1)
        let remaining = await outbox.count()
        XCTAssertEqual(remaining, 0)
        engine.dispose()
    }

    func testBadRequestIsolatesTheBadItemBySplitting() async {
        let (outbox, clock, timers) = newFixtures()
        await seed(outbox, 4)
        let transport = AFFakeTransport { request, index in
            if request.items.contains(where: { ($0["messageId"] as? String) == "msg00002" }) {
                return afTestJSONResponse(["error": "bad"], status: 400)
            }
            return try AFFakeTransport.defaultResponder(request, index)
        }
        let engine = makeEngine(outbox, transport, clock: clock, timers: timers)
        await engine.flush()
        let remaining = await outbox.count()
        XCTAssertEqual(remaining, 0) // good items sent, bad one dropped
        engine.dispose()
    }

    func testOnlyOneFlushRunsAtATime() async {
        let (outbox, clock, timers) = newFixtures()
        await seed(outbox, 1)
        let transport = AFFakeTransport()
        let engine = makeEngine(outbox, transport, clock: clock, timers: timers)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                group.addTask { await engine.flush() }
            }
        }
        XCTAssertEqual(transport.batches.count, 1)
        engine.dispose()
    }

    func testRegistrationHappensBeforeTheFirstBatch() async {
        let (outbox, clock, timers) = newFixtures()
        await seed(outbox, 1)
        let transport = AFFakeTransport()
        let registered = AFFlag()
        let engine = makeEngine(outbox, transport, clock: clock, timers: timers, register: {
            registered.value = true
            return AFSendResult(.ok, httpStatus: 201)
        })
        await engine.flush()
        XCTAssertTrue(registered.value)
        XCTAssertEqual(transport.batches.count, 1)
        let remaining = await outbox.count()
        XCTAssertEqual(remaining, 0)
        engine.dispose()
    }

    func testRegistrationFailureBlocksTheFirstBatch() async {
        let (outbox, clock, timers) = newFixtures()
        await seed(outbox, 1)
        let transport = AFFakeTransport()
        let registered = AFFlag()
        let engine = makeEngine(outbox, transport, clock: clock, timers: timers, register: {
            registered.value = true
            return AFSendResult(.retry)
        })
        await engine.flush()
        XCTAssertTrue(registered.value)
        XCTAssertTrue(transport.batches.isEmpty)
        let remaining = await outbox.count()
        XCTAssertEqual(remaining, 1)
        engine.dispose()
    }

    func testItemsMissingFromTheResultsAreKept() async {
        let (outbox, clock, timers) = newFixtures()
        await seed(outbox, 2)
        let transport = AFFakeTransport { _, _ in
            afTestJSONResponse(["results": [["i": 0, "status": "ok"]]])
        }
        let engine = makeEngine(outbox, transport, clock: clock, timers: timers)
        await engine.flush()
        let remaining = await outbox.count()
        XCTAssertEqual(remaining, 1)
        engine.dispose()
    }

    func testDisposeStopsFlushingAndCancelsThePendingRetry() async {
        let (outbox, clock, timers) = newFixtures()
        await seed(outbox, 1)
        let transport = AFFakeTransport { _, _ in AFHTTPResponse(status: 503) }
        let engine = makeEngine(outbox, transport, clock: clock, timers: timers)
        await engine.flush()
        XCTAssertEqual(timers.live.count, 1)
        engine.dispose()
        XCTAssertTrue(timers.live.isEmpty)
        let before = transport.batches.count
        await engine.flush(force: true)
        XCTAssertEqual(transport.batches.count, before)
    }

    func testBatchSizeIsClampedToOneThroughFiveHundred() {
        let (outbox, clock, timers) = newFixtures()
        let transport = AFFakeTransport()
        let small = makeEngine(outbox, transport, clock: clock, timers: timers, batchSize: 0)
        XCTAssertEqual(small.currentBatchSize, 1)
        let large = makeEngine(outbox, transport, clock: clock, timers: timers, batchSize: 9999)
        XCTAssertEqual(large.currentBatchSize, 500)
    }
}
