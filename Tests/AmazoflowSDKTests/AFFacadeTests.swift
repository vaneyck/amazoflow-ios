import XCTest
@testable import AmazoflowSDK
@testable import AmazoflowCore

/// Records the operations it receives, in arrival order.
private actor Recorder {
    private(set) var values: [String] = []

    func append(_ value: String) {
        values.append(value)
    }
}

/// Transport that never reaches the network. Every send fails, which the sync client treats as a retry.
private struct OfflineTransport: AFHTTPTransport {
    func send(_ request: AFHTTPRequest) async throws -> AFHTTPResponse {
        throw URLError(.notConnectedToInternet)
    }
}

private struct FixedDeviceInfo: AFDeviceInfoSource {
    func read() async -> AFRawDeviceInfo {
        AFRawDeviceInfo(appId: "test.app", appVersion: "1.0", appBuild: "1", platform: "ios")
    }
}

/// Timers that never fire, so no flush or retry runs during a test.
private struct SilentTimers: AFTimerFactory {
    private final class Cancel: AFCancellable {
        func cancel() {}
    }

    func schedule(after seconds: TimeInterval, _ fire: @escaping @Sendable () -> Void) -> AFCancellable {
        Cancel()
    }
}

final class AFFacadeTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
    private let publishableKey = "pk_test_abcdefghijklmnopqrstuvwx"

    /// Options that add no lifecycle or screen items, so the outbox holds only the calls under test.
    private var quietOptions: AmazoflowOptions {
        AmazoflowOptions(flushInterval: 3600, autocaptureLifecycle: false, autocaptureScreens: false)
    }

    /// An outbox on the same fixed clock as the runtime, so items are not aged out as expired.
    private func makeOutbox() -> AFMemoryOutboxStore {
        let now = fixedNow
        return AFMemoryOutboxStore(clock: { now })
    }

    /// A facade whose core keeps its outbox and state in memory.
    private func makeFacade(outbox: AFMemoryOutboxStore) -> AFFacade {
        let now = fixedNow
        return AFFacade(runtime: AFRuntime(clock: { now })) { key, options in
            AFCore(publishableKey: key, options: options, outbox: outbox,
                   stateStore: AFMemoryStateStore(), deviceInfo: FixedDeviceInfo(),
                   transport: OfflineTransport(), clock: { now },
                   timerFactory: SilentTimers(), pendingEvents: nil)
        }
    }

    func testQueueRunsOperationsInEnqueueOrder() async {
        let recorder = Recorder()
        let queue = AFCallQueue(target: recorder)
        for index in 0..<200 {
            queue.enqueue { target in
                await target.append("op-\(index)")
            }
        }
        await withCheckedContinuation { continuation in
            queue.enqueue { target in
                await target.append("done")
                continuation.resume()
            }
        }
        let values = await recorder.values
        XCTAssertEqual(values, (0..<200).map { "op-\($0)" } + ["done"])
    }

    func testCallsBeforeInitializeAreReplayedInOrder() async {
        let outbox = makeOutbox()
        let facade = makeFacade(outbox: outbox)

        facade.enqueue { await $0.identify("user-1") }
        facade.enqueue { await $0.track("First") }
        facade.enqueue { await $0.track("Second") }

        XCTAssertNil(facade.installationId)
        await facade.initializeAndWait(publishableKey: publishableKey, options: quietOptions)

        let items = await outbox.peek(100)
        let kinds = items.map { item -> String in
            (item["kind"] as? String) == "event" ? (item["name"] as? String ?? "") : (item["kind"] as? String ?? "")
        }
        XCTAssertEqual(kinds, ["identify", "First", "Second"])
        XCTAssertNotNil(facade.installationId)
    }

    func testCallsAfterInitializeAreOrderedWithReplayedCalls() async {
        let outbox = makeOutbox()
        let facade = makeFacade(outbox: outbox)

        facade.enqueue { await $0.track("Early") }
        facade.initialize(publishableKey: publishableKey, options: quietOptions)
        facade.enqueue { await $0.track("Late") }
        await facade.flushAndWait()

        let names = await outbox.peek(100).map { $0["name"] as? String ?? "" }
        XCTAssertEqual(names, ["Early", "Late"])
    }

    func testCallsAreDroppedWhenSDKIsDisabled() async {
        let outbox = makeOutbox()
        let facade = makeFacade(outbox: outbox)
        var options = quietOptions
        options.enabled = false

        facade.enqueue { await $0.track("Ignored") }
        await facade.initializeAndWait(publishableKey: publishableKey, options: options)
        facade.enqueue { await $0.track("AlsoIgnored") }
        await facade.flushAndWait()

        let count = await outbox.count()
        XCTAssertEqual(count, 0)
        XCTAssertNil(facade.installationId)
    }
}
