import XCTest
@testable import AmazoflowCore

private let validNid = "n_tnji6ah25mqmngb45ept"

final class NativePendingEventSourceTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "amazoflow.tests.native.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    private func event(_ type: AFEventType, _ at: Double, actionId: String? = nil,
                       deepLink: String? = nil, metadataJSON: String? = nil) -> AFPendingEvent {
        AFPendingEvent(type: type, nid: validNid, actionId: actionId, deepLink: deepLink,
                       metadataJSON: metadataJSON, timestampMs: at)
    }

    func testDrainReturnsDictionariesOldestFirstAndClearsStore() async {
        let store = AFPendingStore(defaults: defaults)
        let first = event(.opened, 1, deepLink: "https://a.test", metadataJSON: #"{"k":"v"}"#)
        let second = event(.actionTapped, 2, actionId: "reply")
        store.append(first)
        store.append(second)

        let source = AFNativePendingEventSource(store: store)
        let drained = await source.drainPendingEvents()

        XCTAssertEqual(drained.count, 2)
        XCTAssertEqual(drained[0]["type"] as? String, "opened")
        XCTAssertEqual(drained[0]["at"] as? Double, 1)
        XCTAssertEqual(drained[0]["dl"] as? String, "https://a.test")
        XCTAssertEqual(drained[0]["m"] as? String, #"{"k":"v"}"#)
        XCTAssertEqual(drained[1]["type"] as? String, "action_tapped")
        XCTAssertEqual(drained[1]["actionId"] as? String, "reply")
        XCTAssertNil(drained[1]["dl"])

        // The events are the same as the store's own dictionaries, in the same order.
        XCTAssertEqual(drained[0] as NSDictionary, first.dictionary as NSDictionary)
        XCTAssertEqual(drained[1] as NSDictionary, second.dictionary as NSDictionary)

        let again = await source.drainPendingEvents()
        XCTAssertTrue(again.isEmpty, "drain clears the store")
    }

    func testEmptyStoreDrainsToEmptyList() async {
        let source = AFNativePendingEventSource(store: AFPendingStore(defaults: defaults))
        let drained = await source.drainPendingEvents()
        XCTAssertTrue(drained.isEmpty)
    }

    func testDrainedDictionariesParseWithTheSharedParser() async {
        let store = AFPendingStore(defaults: defaults)
        store.append(event(.dismissed, 1_796_212_800_000))
        store.append(event(.opened, 1_796_212_800_500, metadataJSON: #"{"campaign":"spring"}"#))
        let source = AFNativePendingEventSource(store: store)

        let parsed = (await source.drainPendingEvents()).compactMap {
            AFPendingEventParser.parse($0, fallbackAt: Date(timeIntervalSince1970: 0))
        }

        XCTAssertEqual(parsed.map { $0.type }, ["dismissed", "opened"])
        XCTAssertEqual(parsed.map { $0.isOpen }, [false, true])
        XCTAssertEqual(parsed[0].at, Date(timeIntervalSince1970: 1_796_212_800))
        XCTAssertEqual(parsed[1].at, Date(timeIntervalSince1970: 1_796_212_800.5))
        XCTAssertEqual(parsed[1].metadata?["campaign"] as? String, "spring")
    }

    func testSourceUsesTheStoreKeyAndCap() async {
        let store = AFPendingStore(defaults: defaults)
        for index in 0..<(AFPendingStore.maxEvents + 3) {
            store.append(event(.opened, Double(index)))
        }
        let drained = await AFNativePendingEventSource(store: store).drainPendingEvents()
        XCTAssertEqual(drained.count, AFPendingStore.maxEvents)
        XCTAssertEqual(drained.first?["at"] as? Double, 3)
        XCTAssertEqual(AFPendingStore.defaultKey, "af_pending_events")
    }
}
