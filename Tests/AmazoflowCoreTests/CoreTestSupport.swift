import Foundation
import XCTest
@testable import AmazoflowCore

// Test helpers for CoreTests, CoreNotificationTests and RuntimeTests (port of test/support/harness.dart
// and test/support/fakes.dart). Clock, timers and the fake transport are shared with the other
// test files (AFFakeClock, AFFakeTimers, AFFakeTransport), so nothing here sleeps.

/// Message ids from a counter: `uuid0000-0000-4000-8000-000000000000`, `uuid0001-...`, as the Dart
/// harness builds them.
final class CoreUUIDCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> String {
        let value: Int = locked {
            let current = count
            count += 1
            return current
        }
        let digits = String(value)
        let padded = String(repeating: "0", count: max(0, 4 - digits.count)) + digits
        return "uuid\(padded)-0000-4000-8000-000000000000"
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// Device facts that a test can change between launches (port of `FakeDeviceInfo`).
final class FakeDeviceInfo: AFDeviceInfoSource, @unchecked Sendable {
    /// The default device, as the Dart fake reports it.
    static let defaultInfo = AFRawDeviceInfo(
        appId: "com.example.app", appVersion: "1.0.0", appBuild: "1", platform: "android",
        osVersion: "14", manufacturer: "Google", model: "Pixel", timezone: "Europe/London",
        utcOffsetMinutes: 0, locales: ["en-GB"], notificationAuthorization: "authorized",
        darkMode: false, textScale: 1.0)

    private let lock = NSLock()
    private var current: AFRawDeviceInfo
    private var readCount = 0

    init(_ info: AFRawDeviceInfo = FakeDeviceInfo.defaultInfo) {
        current = info
    }

    var info: AFRawDeviceInfo {
        get { locked { current } }
        set { locked { current = newValue } }
    }

    /// Number of reads so far.
    var reads: Int { locked { readCount } }

    func read() async -> AFRawDeviceInfo {
        locked {
            readCount += 1
            return current
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// Stands in for the native pending-events store: `store` is what the native side holds. A drain
/// returns it all and clears it (port of `FakePendingEvents`).
final class FakePendingEvents: AFPendingEventSource, @unchecked Sendable {
    private let lock = NSLock()
    private var held: [AFJSON] = []
    private var drainCount = 0

    var store: [AFJSON] {
        get { locked { held } }
        set { locked { held = newValue } }
    }

    /// Number of drains so far.
    var drains: Int { locked { drainCount } }

    func drainPendingEvents() async -> [AFJSON] {
        locked {
            drainCount += 1
            let out = held
            held = []
            return out
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// Event as the Android store writes it (no `type`, ISO `ts`).
func coreAndroidPending(_ nid: String, ts: String = "2026-12-02T12:00:00.000Z", dl: String? = nil,
                        m: AFJSON? = nil) -> AFJSON {
    var event: AFJSON = ["nid": nid, "ts": ts, "origin": "push"]
    if let dl = dl { event["dl"] = dl }
    if let m = m { event["m"] = coreJSON(m) }
    return event
}

/// Event as the iOS store writes it (`type`, `at` in epoch ms, `m` as JSON text).
func coreIOSPending(_ nid: String, _ type: String, actionId: String? = nil,
                    atMs: Double = 1_796_212_800_000, dl: String? = nil, m: AFJSON? = nil) -> AFJSON {
    var event: AFJSON = ["type": type, "nid": nid, "at": atMs]
    if let actionId = actionId { event["actionId"] = actionId }
    if let dl = dl { event["dl"] = dl }
    if let m = m { event["m"] = coreJSON(m) }
    return event
}

/// Canonical JSON text (sorted keys) of a value, for comparing JSON-like dictionaries and arrays.
func coreJSON(_ value: Any?) -> String {
    let object: Any = value ?? NSNull()
    guard let data = try? JSONSerialization.data(withJSONObject: object,
                                                 options: [.fragmentsAllowed, .sortedKeys]) else {
        return "<not JSON>"
    }
    return String(decoding: data, as: UTF8.self)
}

/// A dictionary of `count` integer properties named `k0`, `k1`, ...
func coreKeys(_ count: Int) -> AFJSON {
    var out: AFJSON = [:]
    for i in 0..<count {
        out["k\(i)"] = i
    }
    return out
}

/// Thread-safe collector for values delivered by handlers.
final class CoreRecorder<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [T] = []

    func append(_ value: T) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    var items: [T] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

/// One SDK core with its fakes, the port of `Harness` in test/support/harness.dart. The core is
/// created but not started: tests call `await h.core.start()`.
final class AFHarness {
    /// Both autocapture switches off, as `_quiet` in the Dart tests.
    static let quiet = AmazoflowOptions(autocaptureLifecycle: false, autocaptureScreens: false)

    /// 2026-12-02T12:00:00Z, the Dart harness start time.
    static let defaultStart = AFISO8601.parse("2026-12-02T12:00:00.000Z")!

    let clock: AFFakeClock
    let info: FakeDeviceInfo
    let state: AFMemoryStateStore
    let outbox: AFMemoryOutboxStore
    let transport: AFFakeTransport
    let timers: AFFakeTimers
    let pending: FakePendingEvents?
    let core: AFCore

    init(options: AmazoflowOptions = AmazoflowOptions(),
         info: FakeDeviceInfo? = nil,
         state: AFMemoryStateStore? = nil,
         outbox: AFMemoryOutboxStore? = nil,
         transport: AFFakeTransport? = nil,
         start: Date? = nil,
         pending: FakePendingEvents? = nil) {
        let clock = AFFakeClock(start ?? AFHarness.defaultStart)
        let info = info ?? FakeDeviceInfo()
        let state = state ?? AFMemoryStateStore()
        let outbox = outbox ?? AFMemoryOutboxStore(maxQueue: options.maxQueue, clock: clock.clock)
        let transport = transport ?? AFFakeTransport()
        let timers = AFFakeTimers()
        let counter = CoreUUIDCounter()
        self.clock = clock
        self.info = info
        self.state = state
        self.outbox = outbox
        self.transport = transport
        self.timers = timers
        self.pending = pending
        // A long interval keeps the periodic timer out of the way. The Dart core sends `flutter`.
        let coreOptions = AmazoflowOptions(
            host: "https://example.test",
            flushInterval: 3600,
            batchSize: options.batchSize,
            maxQueue: options.maxQueue,
            autocaptureLifecycle: options.autocaptureLifecycle,
            autocaptureScreens: options.autocaptureScreens,
            debugLogging: options.debugLogging,
            sdkWrapper: "flutter")
        core = AFCore(
            publishableKey: "pk_test_abcdefghijklmnopqrstuvwx",
            options: coreOptions,
            outbox: outbox,
            stateStore: state,
            deviceInfo: info,
            transport: transport,
            clock: clock.clock,
            uuid: { counter.next() },
            timerFactory: timers,
            pendingEvents: pending)
    }

    /// Moves the fake clock forward.
    func advance(_ seconds: TimeInterval) {
        clock.now = clock.now.addingTimeInterval(seconds)
    }

    /// Every item in the outbox (up to 1000).
    func queued() async -> [AFJSON] {
        await outbox.peek(1000)
    }

    /// Names of the queued `event` items, in order.
    func queuedNames() async -> [String] {
        (await queued()).filter { ($0["kind"] as? String) == "event" }
            .compactMap { $0["name"] as? String }
    }
}

/// Initializes `rt` with `h.core` as the core, as the Dart `init` helpers do.
func coreInitialize(_ rt: AFRuntime, _ h: AFHarness, enabled: Bool = true,
                    screens: Bool = true) async {
    let core = h.core
    await rt.initialize(
        publishableKey: "pk_test_abcdefghijklmnopqrstuvwx",
        options: AmazoflowOptions(autocaptureLifecycle: false, autocaptureScreens: screens,
                                  enabled: enabled),
        coreFactory: { _, _ in core })
}
