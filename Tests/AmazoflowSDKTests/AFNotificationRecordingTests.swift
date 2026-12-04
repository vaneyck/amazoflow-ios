import XCTest
@testable import AmazoflowSDK
@testable import AmazoflowCore

final class AFNotificationRecordingTests: XCTestCase {
    private let nid = "n_abcdefghijklmnopqrst"
    private let at = Date(timeIntervalSince1970: 1_700_000_000.5)
    private var store: AFPendingStore!

    override func setUp() {
        super.setUp()
        // A unique key, so runs never see each other's events in UserDefaults.standard.
        store = AFPendingStore(defaults: .standard, key: "af_test_\(UUID().uuidString)")
    }

    override func tearDown() {
        _ = store.drain()
        store = nil
        super.tearDown()
    }

    private func userInfo(_ json: String) -> [AnyHashable: Any] {
        ["af": json]
    }

    private var payloadJSON: String {
        #"{"v":1,"nid":"n_abcdefghijklmnopqrst","dl":"https://example.com/p","m":{"k":1}}"#
    }

    func testDefaultActionRecordsOpenWithPayloadFields() {
        let recorded = AFNotificationSupport.record(
            userInfo: userInfo(payloadJSON),
            actionIdentifier: AFPendingEvent.defaultActionIdentifier,
            at: at,
            store: store)

        XCTAssertTrue(recorded)
        let events = store.drain()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.type, .opened)
        XCTAssertEqual(events.first?.nid, nid)
        XCTAssertNil(events.first?.actionId)
        XCTAssertEqual(events.first?.deepLink, "https://example.com/p")
        XCTAssertEqual(events.first?.metadataJSON, #"{"k":1}"#)
        XCTAssertEqual(events.first?.timestampMs, 1_700_000_000_500)
    }

    func testActionButtonRecordsActionTappedWithActionId() {
        let recorded = AFNotificationSupport.record(
            userInfo: userInfo(payloadJSON), actionIdentifier: "reply", at: at, store: store)

        XCTAssertTrue(recorded)
        let events = store.drain()
        XCTAssertEqual(events.first?.type, .actionTapped)
        XCTAssertEqual(events.first?.actionId, "reply")
    }

    func testDismissalRecordsDismissed() {
        let recorded = AFNotificationSupport.record(
            userInfo: userInfo(payloadJSON),
            actionIdentifier: AFPendingEvent.dismissActionIdentifier,
            at: at,
            store: store)

        XCTAssertTrue(recorded)
        XCTAssertEqual(store.drain().first?.type, .dismissed)
    }

    func testNonAmazoFlowPushRecordsNothing() {
        let recorded = AFNotificationSupport.record(
            userInfo: ["aps": ["alert": "hello"]],
            actionIdentifier: AFPendingEvent.defaultActionIdentifier,
            at: at,
            store: store)

        XCTAssertFalse(recorded)
        XCTAssertTrue(store.drain().isEmpty)
    }

    func testMalformedPayloadRecordsNothing() {
        let recorded = AFNotificationSupport.record(
            userInfo: userInfo(#"{"v":2,"nid":"n_abcdefghijklmnopqrst"}"#),
            actionIdentifier: AFPendingEvent.defaultActionIdentifier,
            at: at,
            store: store)

        XCTAssertFalse(recorded)
        XCTAssertTrue(store.drain().isEmpty)
    }
}
