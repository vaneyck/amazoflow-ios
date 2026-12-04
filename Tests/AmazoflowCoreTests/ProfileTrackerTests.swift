import Foundation
import XCTest
@testable import AmazoflowCore

/// Tests of `AFProfileTracker` and `AFProfileCollector` (port of the behaviour in
/// lib/src/profile.dart; the Dart code is only exercised through core_test.dart, which needs the
/// core harness and is ported later).
final class ProfileTrackerTests: XCTestCase {

    func testEnsureRegisteredSendsDevicesOnce() async {
        let api = ProfileFakeSyncAPI()
        let (tracker, _, _) = makeTracker(api: api)

        let first = await tracker.ensureRegistered()
        let second = await tracker.ensureRegistered()

        XCTAssertEqual(first.status, .ok)
        XCTAssertEqual(second.status, .ok)
        XCTAssertEqual(api.registrations.count, 1)
        XCTAssertTrue(tracker.registered)
        XCTAssertNotNil(tracker.lastSent)
    }

    func testRegistrationSendsTheCurrentProfile() async {
        let api = ProfileFakeSyncAPI()
        let (tracker, _, _) = makeTracker(api: api, pushToken: "tok-1", firstOpenAt: "2026-12-02T12:00:00.000Z")

        _ = await tracker.ensureRegistered()

        let sent = api.registrations.first ?? [:]
        XCTAssertEqual(AFProfile.canonicalJSON(sent["push"]), #"{"provider":"fcm","token":"tok-1"}"#)
        XCTAssertEqual((sent["app"] as? [String: Any])?["firstOpenAt"] as? String,
                       "2026-12-02T12:00:00.000Z")
    }

    func testUnchangedHashSkipsRegistration() async {
        let api = ProfileFakeSyncAPI()
        let device = ProfileFakeDeviceInfo()
        let current = await AFProfileCollector(source: device).collect(pushToken: nil, firstOpenAt: nil)
        let (tracker, _, persisted) = makeTracker(api: api, source: device,
                                                  initialSent: current,
                                                  initialHash: AFProfile.hash(current))

        let result = await tracker.ensureRegistered()

        XCTAssertEqual(result.status, .ok)
        XCTAssertTrue(api.registrations.isEmpty)
        XCTAssertTrue(tracker.registered)
        XCTAssertTrue(persisted.values.isEmpty, "a skipped registration persists nothing")
    }

    func testChangedHashRegistersAgain() async {
        let api = ProfileFakeSyncAPI()
        let device = ProfileFakeDeviceInfo()
        let old = AFProfile.build(AFRawDeviceInfo(appVersion: "0.9"), pushToken: nil, firstOpenAt: nil)
        let (tracker, _, _) = makeTracker(api: api, source: device, initialSent: old,
                                          initialHash: AFProfile.hash(old))

        let result = await tracker.ensureRegistered()

        XCTAssertEqual(result.status, .ok)
        XCTAssertEqual(api.registrations.count, 1)
    }

    func testNoPriorSendAlwaysRegisters() async {
        // With no stored profile the hash is never trusted, even when it matches.
        let api = ProfileFakeSyncAPI()
        let device = ProfileFakeDeviceInfo()
        let current = await AFProfileCollector(source: device).collect(pushToken: nil, firstOpenAt: nil)
        let (tracker, _, _) = makeTracker(api: api, source: device, initialSent: nil,
                                          initialHash: AFProfile.hash(current))

        _ = await tracker.ensureRegistered()

        XCTAssertEqual(api.registrations.count, 1)
    }

    func testBadRequestContinuesAsRegistered() async {
        let api = ProfileFakeSyncAPI()
        api.registerResults = [AFSendResult(.badRequest, httpStatus: 400)]
        let (tracker, _, persisted) = makeTracker(api: api)

        let result = await tracker.ensureRegistered()

        XCTAssertEqual(result.status, .badRequest)
        XCTAssertTrue(tracker.registered)
        XCTAssertNotNil(tracker.lastSent)
        XCTAssertEqual(persisted.values.count, 1)
    }

    func testFailureLeavesTheTrackerUnregisteredAndRetries() async {
        let api = ProfileFakeSyncAPI()
        api.registerResults = [AFSendResult(.retry), AFSendResult(.ok)]
        let (tracker, _, persisted) = makeTracker(api: api)

        let failed = await tracker.ensureRegistered()

        XCTAssertEqual(failed.status, .retry)
        XCTAssertFalse(tracker.registered)
        XCTAssertNil(tracker.lastSent)
        XCTAssertTrue(persisted.values.isEmpty)

        let retried = await tracker.ensureRegistered()

        XCTAssertEqual(retried.status, .ok)
        XCTAssertEqual(api.registrations.count, 2)
        XCTAssertTrue(tracker.registered)
    }

    func testUnauthorizedAlsoLeavesTheTrackerUnregistered() async {
        let api = ProfileFakeSyncAPI()
        api.registerResults = [AFSendResult(.unauthorized, httpStatus: 401)]
        let (tracker, _, _) = makeTracker(api: api)

        let result = await tracker.ensureRegistered()

        XCTAssertEqual(result.status, .unauthorized)
        XCTAssertFalse(tracker.registered)
    }

    func testRegistrationPersistsTheProfileAndItsHash() async {
        let api = ProfileFakeSyncAPI()
        let (tracker, _, persisted) = makeTracker(api: api)

        _ = await tracker.ensureRegistered()

        XCTAssertEqual(persisted.values.count, 1)
        let (profile, hash) = persisted.values[0]
        XCTAssertEqual(hash, AFProfile.hash(profile))
        XCTAssertEqual(AFProfile.canonicalJSON(profile), AFProfile.canonicalJSON(api.registrations[0]))
    }

    func testRefreshBeforeRegistrationDoesNothing() async {
        let api = ProfileFakeSyncAPI()
        let device = ProfileFakeDeviceInfo()
        let (tracker, deltas, persisted) = makeTracker(api: api, source: device)
        device.info = AFRawDeviceInfo(appVersion: "2.0.0")

        await tracker.refresh()

        XCTAssertTrue(deltas.values.isEmpty)
        XCTAssertTrue(persisted.values.isEmpty)
        XCTAssertEqual(device.reads, 0, "refresh does not even read the device before registration")
    }

    func testRefreshSendsOnlyChangedGroupsAndPersists() async {
        let api = ProfileFakeSyncAPI()
        let device = ProfileFakeDeviceInfo()
        let (tracker, deltas, persisted) = makeTracker(api: api, source: device)
        _ = await tracker.ensureRegistered()

        device.info = ProfileFakeDeviceInfo.defaultInfo.with { $0.notificationAuthorization = "denied" }
        tracker.pushToken = "tok-1"
        await tracker.refresh()

        XCTAssertEqual(deltas.values.count, 1)
        XCTAssertEqual(AFProfile.canonicalJSON(deltas.values[0]),
                       #"{"notifications":{"authorization":"denied"},"push":{"provider":"fcm","token":"tok-1"}}"#)
        XCTAssertEqual(persisted.values.count, 2)
        let (profile, hash) = persisted.values[1]
        XCTAssertEqual(hash, AFProfile.hash(profile))
        XCTAssertEqual(AFProfile.canonicalJSON(tracker.lastSent), AFProfile.canonicalJSON(profile))
    }

    func testRefreshWithNoChangeEnqueuesNothing() async {
        let api = ProfileFakeSyncAPI()
        let device = ProfileFakeDeviceInfo()
        let (tracker, deltas, persisted) = makeTracker(api: api, source: device)
        _ = await tracker.ensureRegistered()

        await tracker.refresh()

        XCTAssertTrue(deltas.values.isEmpty)
        XCTAssertEqual(persisted.values.count, 1, "only the registration persisted")
    }

    func testARefreshedDeltaIsNotSentTwice() async {
        let api = ProfileFakeSyncAPI()
        let device = ProfileFakeDeviceInfo()
        let (tracker, deltas, _) = makeTracker(api: api, source: device)
        _ = await tracker.ensureRegistered()

        device.info = ProfileFakeDeviceInfo.defaultInfo.with { $0.timezone = "Asia/Tokyo" }
        await tracker.refresh()
        await tracker.refresh()

        XCTAssertEqual(deltas.values.count, 1)
        XCTAssertEqual(AFProfile.canonicalJSON(deltas.values[0]),
                       #"{"locale":{"languages":["en-GB"],"locale":"en-GB","region":"GB","timezone":"Asia/Tokyo","utcOffsetMinutes":0}}"#)
    }

    func testSetterChangesTheProfileUsedAtRegistration() async {
        let api = ProfileFakeSyncAPI()
        let (tracker, _, _) = makeTracker(api: api)
        tracker.pushToken = "late-token"
        tracker.firstOpenAt = "2026-12-03T08:00:00.000Z"

        _ = await tracker.ensureRegistered()

        XCTAssertEqual(tracker.pushToken, "late-token")
        XCTAssertEqual(tracker.firstOpenAt, "2026-12-03T08:00:00.000Z")
        let sent = api.registrations.first ?? [:]
        XCTAssertEqual(AFProfile.canonicalJSON(sent["push"]), #"{"provider":"fcm","token":"late-token"}"#)
    }

    func testCollectorBuildsFromTheSource() async {
        let device = ProfileFakeDeviceInfo()
        let profile = await AFProfileCollector(source: device, sdkWrapper: "flutter")
            .collect(pushToken: "t", firstOpenAt: nil)

        XCTAssertEqual(device.reads, 1)
        XCTAssertEqual((profile["app"] as? [String: Any])?["sdkWrapper"] as? String, "flutter")
        XCTAssertEqual(AFProfile.canonicalJSON(profile["push"]), #"{"provider":"fcm","token":"t"}"#)
    }

    // MARK: - Helpers

    /// Builds a tracker over the fakes. Returns the recorded deltas and persisted profiles too.
    private func makeTracker(api: ProfileFakeSyncAPI,
                             source: ProfileFakeDeviceInfo = ProfileFakeDeviceInfo(),
                             initialSent: AFJSON? = nil,
                             initialHash: String? = nil,
                             pushToken: String? = nil,
                             firstOpenAt: String? = nil)
        -> (AFProfileTracker, ProfileRecorder<AFJSON>, ProfileRecorder<(AFJSON, String)>) {
        let deltas = ProfileRecorder<AFJSON>()
        let persisted = ProfileRecorder<(AFJSON, String)>()
        let tracker = AFProfileTracker(
            collector: AFProfileCollector(source: source),
            initialSent: initialSent,
            initialHash: initialHash,
            api: api,
            enqueueDelta: { deltas.append($0) },
            persist: { persisted.append(($0, $1)) },
            pushToken: pushToken,
            firstOpenAt: firstOpenAt)
        return (tracker, deltas, persisted)
    }
}

/// Collects values from the tracker's closures.
fileprivate final class ProfileRecorder<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [T] = []

    var values: [T] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func append(_ value: T) {
        lock.lock()
        defer { lock.unlock() }
        stored.append(value)
    }
}

/// Scripted `AFSyncAPI`. `/devices` answers the queued `registerResults` (then `ok`), and each
/// profile sent is recorded.
fileprivate final class ProfileFakeSyncAPI: AFSyncAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var queued: [AFSendResult] = []
    private var sent: [AFJSON] = []

    var registerResults: [AFSendResult] {
        get { locked { queued } }
        set { locked { queued = newValue } }
    }

    var registrations: [AFJSON] {
        locked { sent }
    }

    func registerDevice(_ profile: AFJSON) async -> AFSendResult {
        locked {
            sent.append(profile)
            return queued.isEmpty ? AFSendResult(.ok) : queued.removeFirst()
        }
    }

    func sendBatch(_ items: [AFJSON]) async -> AFSendResult {
        AFSendResult(.ok)
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// Scriptable device facts that count their reads.
fileprivate final class ProfileFakeDeviceInfo: AFDeviceInfoSource, @unchecked Sendable {
    static let defaultInfo = AFRawDeviceInfo(
        appId: "com.example.app", appVersion: "1.0.0", appBuild: "1", platform: "android",
        osVersion: "14", manufacturer: "Google", model: "Pixel", timezone: "Europe/London",
        utcOffsetMinutes: 0, locales: ["en-GB"], notificationAuthorization: "authorized",
        darkMode: false, textScale: 1.0)

    private let lock = NSLock()
    private var currentInfo = ProfileFakeDeviceInfo.defaultInfo
    private var readCount = 0

    var info: AFRawDeviceInfo {
        get { locked { currentInfo } }
        set { locked { currentInfo = newValue } }
    }

    var reads: Int {
        locked { readCount }
    }

    func read() async -> AFRawDeviceInfo {
        locked {
            readCount += 1
            return currentInfo
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

fileprivate extension AFRawDeviceInfo {
    /// Returns a copy with `change` applied.
    func with(_ change: (inout AFRawDeviceInfo) -> Void) -> AFRawDeviceInfo {
        var copy = self
        change(&copy)
        return copy
    }
}
