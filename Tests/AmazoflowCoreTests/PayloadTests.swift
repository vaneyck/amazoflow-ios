import XCTest
@testable import AmazoflowCore

private let validNid = "n_tnji6ah25mqmngb45ept"  // spec/fixtures/nid/hmac.json

final class AFPayloadTests: XCTestCase {
  func testParsesFullPayload() {
    let json = #"{"v":1,"nid":"n_tnji6ah25mqmngb45ept","dl":"https://hidetheword.app/v/1","m":{"b":2,"a":"x"}}"#
    let payload = AFPayload.parse(json: json)
    XCTAssertEqual(payload?.nid, validNid)
    XCTAssertEqual(payload?.deepLink, "https://hidetheword.app/v/1")
    XCTAssertEqual(payload?.metadataJSON, #"{"a":"x","b":2}"#)
  }

  func testOmittedDeepLinkAndMetadataAreNil() {
    let payload = AFPayload.parse(json: #"{"v":1,"nid":"n_tnji6ah25mqmngb45ept"}"#)
    XCTAssertEqual(payload?.nid, validNid)
    XCTAssertNil(payload?.deepLink)
    XCTAssertNil(payload?.metadataJSON)
  }

  func testEmptyDeepLinkIsNil() {
    let payload = AFPayload.parse(json: #"{"v":1,"nid":"n_tnji6ah25mqmngb45ept","dl":""}"#)
    XCTAssertNotNil(payload)
    XCTAssertNil(payload?.deepLink)
  }

  func testUnknownKeysAreIgnored() {
    let payload = AFPayload.parse(json: #"{"v":1,"nid":"n_tnji6ah25mqmngb45ept","future":{"x":1}}"#)
    XCTAssertEqual(payload?.nid, validNid)
  }

  func testRejectsOtherVersions() {
    XCTAssertNil(AFPayload.parse(json: #"{"v":2,"nid":"n_tnji6ah25mqmngb45ept"}"#))
    XCTAssertNil(AFPayload.parse(json: #"{"nid":"n_tnji6ah25mqmngb45ept"}"#))
  }

  func testRejectsBadNid() {
    XCTAssertNil(AFPayload.parse(json: #"{"v":1}"#))
    XCTAssertNil(AFPayload.parse(json: #"{"v":1,"nid":"x_tnji6ah25mqmngb45ept"}"#))
    XCTAssertNil(AFPayload.parse(json: #"{"v":1,"nid":"n_tnji6ah25mqmngb45ep"}"#))
    XCTAssertNil(AFPayload.parse(json: #"{"v":1,"nid":"n_TNJI6AH25MQMNGB45EPT"}"#))
    XCTAssertNil(AFPayload.parse(json: #"{"v":1,"nid":"n_tnji6ah25mqmngb45ep0"}"#))
  }

  func testRejectsNonJSON() {
    XCTAssertNil(AFPayload.parse(json: "not json"))
    XCTAssertNil(AFPayload.parse(json: "[1,2]"))
    XCTAssertNil(AFPayload.parse(json: ""))
  }

  func testFromUserInfoReadsAfString() {
    let userInfo: [AnyHashable: Any] = [
      "af": #"{"v":1,"nid":"n_tnji6ah25mqmngb45ept"}"#,
      "gcm.message_id": "123",
    ]
    XCTAssertEqual(AFPayload.from(userInfo: userInfo)?.nid, validNid)
  }

  func testFromUserInfoIgnoresOtherPushes() {
    XCTAssertNil(AFPayload.from(userInfo: ["aps": ["alert": "hi"]]))
    XCTAssertNil(AFPayload.from(userInfo: ["af": 42]))
  }
}

final class AFPendingEventTests: XCTestCase {
  private let payload = AFPayload(nid: validNid, deepLink: "https://hidetheword.app/v/1", metadataJSON: nil)
  private let date = Date(timeIntervalSince1970: 1_800_000_000)

  func testDefaultActionIsOpened() {
    let event = AFPendingEvent.from(actionIdentifier: AFPendingEvent.defaultActionIdentifier,
                                    payload: payload, at: date)
    XCTAssertEqual(event.type, .opened)
    XCTAssertNil(event.actionId)
    XCTAssertEqual(event.deepLink, "https://hidetheword.app/v/1")
    XCTAssertEqual(event.timestampMs, 1_800_000_000_000)
  }

  func testDismissIsDismissed() {
    let event = AFPendingEvent.from(actionIdentifier: AFPendingEvent.dismissActionIdentifier,
                                    payload: payload, at: date)
    XCTAssertEqual(event.type, .dismissed)
    XCTAssertNil(event.actionId)
  }

  func testOtherIdentifierIsActionTapped() {
    let event = AFPendingEvent.from(actionIdentifier: "snooze", payload: payload, at: date)
    XCTAssertEqual(event.type, .actionTapped)
    XCTAssertEqual(event.actionId, "snooze")
  }

  func testDictionaryRoundTripAndPlistTypes() throws {
    let original = AFPendingEvent(type: .actionTapped, nid: validNid, actionId: "snooze",
                                  deepLink: nil, metadataJSON: #"{"a":1}"#, timestampMs: 5)
    let dictionary = original.dictionary
    XCTAssertNil(dictionary["dl"])
    XCTAssertEqual(dictionary["type"] as? String, "action_tapped")
    // Must be storable in UserDefaults (property-list types only).
    XCTAssertNoThrow(try PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0))
    XCTAssertEqual(AFPendingEvent(dictionary: dictionary), original)
  }

  func testInvalidDictionaryIsNil() {
    XCTAssertNil(AFPendingEvent(dictionary: ["type": "delivered", "nid": validNid, "at": 1.0]))
    XCTAssertNil(AFPendingEvent(dictionary: ["type": "opened", "nid": validNid]))
  }
}

final class AFPendingStoreTests: XCTestCase {
  private var defaults: UserDefaults!
  private var suiteName: String!

  override func setUp() {
    super.setUp()
    suiteName = "amazoflow.tests.\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    defaults = nil
    super.tearDown()
  }

  private func event(_ type: AFEventType, _ at: Double) -> AFPendingEvent {
    AFPendingEvent(type: type, nid: validNid, actionId: nil, deepLink: nil,
                   metadataJSON: nil, timestampMs: at)
  }

  func testDrainReturnsOldestFirstAndClears() {
    let store = AFPendingStore(defaults: defaults)
    store.append(event(.opened, 1))
    store.append(event(.dismissed, 2))

    XCTAssertEqual(store.drain(), [event(.opened, 1), event(.dismissed, 2)])
    XCTAssertEqual(store.drain(), [])
  }

  func testCapDropsOldest() {
    let store = AFPendingStore(defaults: defaults)
    for index in 0..<(AFPendingStore.maxEvents + 5) {
      store.append(event(.opened, Double(index)))
    }
    let drained = store.drain()
    XCTAssertEqual(drained.count, AFPendingStore.maxEvents)
    XCTAssertEqual(drained.first?.timestampMs, 5)
    XCTAssertEqual(drained.last?.timestampMs, Double(AFPendingStore.maxEvents + 4))
  }

  func testUnparsableEntriesAreDropped() {
    let entries: [[String: Any]] = [["type": "bogus"], event(.opened, 3).dictionary]
    defaults.set(entries, forKey: AFPendingStore.defaultKey)
    let store = AFPendingStore(defaults: defaults)
    XCTAssertEqual(store.drain(), [event(.opened, 3)])
  }
}
