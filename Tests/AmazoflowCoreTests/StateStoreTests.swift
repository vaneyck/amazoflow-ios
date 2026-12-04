import Foundation
import XCTest
@testable import AmazoflowCore

/// Port of the installation id test in test/outbox_test.dart, plus state store tests for
/// lib/src/storage.dart.
final class StateStoreTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("af_state-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private var stateFile: URL {
        dir.appendingPathComponent("state.json")
    }

    // MARK: - Memory store

    func testMemoryStoreStartsFromInitialStateAndRoundTrips() async {
        let s = AFMemoryStateStore(initial: ["userId": "u1"])
        let first = await s.load()
        XCTAssertEqual(first["userId"] as? String, "u1")

        await s.save(["userId": "u2", "appVersion": "1.0.0"])
        let second = await s.load()
        XCTAssertEqual(second["userId"] as? String, "u2")
        XCTAssertEqual(second["appVersion"] as? String, "1.0.0")
    }

    // MARK: - File store

    func testFileRoundTrip() async {
        let s = AFFileStateStore(url: stateFile)
        let nested: AFJSON = ["id": "s1", "start": "2026-12-02T18:00:03.120Z"]
        await s.save([
            "installationId": "0f1e2d3c-4b5a-4968-8777-665544332211",
            "firstOpenAt": "2026-12-02T18:00:03.120Z",
            "session": nested,
            "count": 3,
            "enabled": true,
        ])

        let loaded = await AFFileStateStore(url: stateFile).load()
        XCTAssertEqual(loaded["installationId"] as? String, "0f1e2d3c-4b5a-4968-8777-665544332211")
        XCTAssertEqual(loaded["firstOpenAt"] as? String, "2026-12-02T18:00:03.120Z")
        XCTAssertEqual((loaded["session"] as? [String: Any])?["id"] as? String, "s1")
        XCTAssertEqual(loaded["count"] as? Int, 3)
        XCTAssertEqual(loaded["enabled"] as? Bool, true)
    }

    func testMissingFileLoadsEmpty() async {
        let loaded = await AFFileStateStore(url: stateFile).load()
        XCTAssertTrue(loaded.isEmpty)
    }

    func testCorruptFileLoadsEmpty() async throws {
        try "{ this is not json".write(to: stateFile, atomically: true, encoding: .utf8)
        let loaded = await AFFileStateStore(url: stateFile).load()
        XCTAssertTrue(loaded.isEmpty)

        // Valid JSON that is not an object is also treated as empty.
        try "[1, 2, 3]".write(to: stateFile, atomically: true, encoding: .utf8)
        let notObject = await AFFileStateStore(url: stateFile).load()
        XCTAssertTrue(notObject.isEmpty)
    }

    func testSaveCreatesTheParentDirectory() async {
        let nested = dir.appendingPathComponent("a/b/c/state.json")
        await AFFileStateStore(url: nested).save(["userId": "u1"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: nested.path))
        let loaded = await AFFileStateStore(url: nested).load()
        XCTAssertEqual(loaded["userId"] as? String, "u1")
    }

    func testSaveLeavesNoTempFile() async {
        await AFFileStateStore(url: stateFile).save(["userId": "u1"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateFile.path + ".tmp"))
    }

    func testConcurrentSavesLeaveValidJSON() async throws {
        let s = AFFileStateStore(url: stateFile)
        let payload = String(repeating: "x", count: 2000)
        await withTaskGroup(of: Void.self) { group in
            for n in 0..<50 {
                group.addTask {
                    await s.save(["n": n, "payload": payload, "tag": "save-\(n)"])
                }
            }
        }

        let data = try Data(contentsOf: stateFile)
        let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let object = try XCTUnwrap(decoded)
        let n = try XCTUnwrap(object["n"] as? Int)
        XCTAssertTrue((0..<50).contains(n))
        XCTAssertEqual(object["tag"] as? String, "save-\(n)")
        XCTAssertEqual((object["payload"] as? String)?.count, 2000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateFile.path + ".tmp"))
    }

    // MARK: - Installation id

    func testInstallationIdIsCreatedOnceAndPersisted() async throws {
        let store = AFFileStateStore(url: stateFile)
        var s1 = await store.load()
        let id1 = await AFInstallation.ensureId(state: &s1, store: store,
                                                generate: { UUID().uuidString.lowercased() })
        var s2 = await store.load()
        let id2 = await AFInstallation.ensureId(state: &s2, store: store,
                                                generate: { "must-not-be-used" })
        XCTAssertEqual(id2, id1)
        XCTAssertEqual(AFInstallation.stateKey, "installationId")
        XCTAssertNotNil(id1.range(
            of: "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$",
            options: .regularExpression))
    }

    func testShortStoredInstallationIdIsReplaced() async {
        let store = AFMemoryStateStore()
        var state: AFJSON = ["installationId": "abc"]
        let id = await AFInstallation.ensureId(state: &state, store: store,
                                               generate: { "fresh-installation-id" })
        XCTAssertEqual(id, "fresh-installation-id")
        XCTAssertEqual(state["installationId"] as? String, "fresh-installation-id")
        let saved = await store.load()
        XCTAssertEqual(saved["installationId"] as? String, "fresh-installation-id")
    }
}
