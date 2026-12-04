import Foundation
import XCTest
@testable import AmazoflowCore

/// Port of test/outbox_test.dart (outbox cases).

/// ISO-8601 UTC with milliseconds, as the wire uses (`2026-12-02T18:00:03.120Z`).
private func isoString(_ date: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
    return f.string(from: date)
}

/// Port of `eventItem` from test/support/fakes.dart.
private func eventItem(_ id: String, name: String = "e", ts: String? = nil,
                       kind: String = "event") -> AFJSON {
    var item: AFJSON = [
        "messageId": id,
        "kind": kind,
        "ts": ts ?? isoString(Date()),
    ]
    if kind == "event" { item["name"] = name }
    if kind == "identify" { item["userId"] = "u" }
    return item
}

private func ids(_ items: [AFJSON]) -> [String] {
    items.compactMap { $0["messageId"] as? String }
}

/// Asserts the message ids of `items`, in order.
private func assertIds(_ items: [AFJSON], _ expected: [String],
                       file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(ids(items), expected, file: file, line: line)
}

/// 2026-12-10T00:00:00Z, the fixed "now" of the Dart expiry test.
private let fixedNow = Date(timeIntervalSince1970: 1_796_860_800)

final class MemoryOutboxStoreTests: XCTestCase {

    func testIsFIFOAndRemovesByMessageId() async {
        let s = AFMemoryOutboxStore()
        await s.add(eventItem("aaaaaaaa1"))
        await s.add(eventItem("aaaaaaaa2"))
        await s.add(eventItem("aaaaaaaa3"))
        assertIds(await s.peek(2), ["aaaaaaaa1", "aaaaaaaa2"])
        await s.remove(["aaaaaaaa2"])
        assertIds(await s.peek(10), ["aaaaaaaa1", "aaaaaaaa3"])
        let count = await s.count()
        XCTAssertEqual(count, 2)
    }

    func testEvictsTheOldestNonIdentifyItemsFirst() async {
        let s = AFMemoryOutboxStore(maxQueue: 3)
        await s.add(eventItem("id000001", kind: "identify"))
        await s.add(eventItem("ev000002"))
        await s.add(eventItem("ev000003"))
        await s.add(eventItem("ev000004")) // evicts ev000002
        assertIds(await s.peek(10), ["id000001", "ev000003", "ev000004"])
    }

    func testEvictsIdentifyItemsOnlyWhenNothingElseIsLeft() async {
        let s = AFMemoryOutboxStore(maxQueue: 2)
        await s.add(eventItem("id000001", kind: "identify"))
        await s.add(eventItem("id000002", kind: "identify"))
        await s.add(eventItem("id000003", kind: "identify"))
        assertIds(await s.peek(10), ["id000002", "id000003"])
    }

    func testDropsItemsOlderThanSevenDays() async {
        let now = fixedNow
        let s = AFMemoryOutboxStore(clock: { now })
        await s.add(eventItem("old00001",
                              ts: isoString(now.addingTimeInterval(-8 * 24 * 3600))))
        await s.add(eventItem("new00001",
                              ts: isoString(now.addingTimeInterval(-6 * 24 * 3600))))
        assertIds(await s.peek(10), ["new00001"])
    }

    func testExpiryUnderstandsFractionsOffsetsAndMissingTimestamps() async {
        let now = fixedNow
        let s = AFMemoryOutboxStore(clock: { now })
        // 2026-12-01T18:00Z: older than the 2026-12-03T00:00Z cutoff.
        await s.add(eventItem("offset01", ts: "2026-12-01T20:00:00+02:00"))
        // Just after the cutoff: kept.
        await s.add(eventItem("frac0001", ts: "2026-12-03T00:00:00.500Z"))
        // No usable ts: kept, as Dart keeps items whose ts does not parse.
        var noTs = eventItem("nots0001")
        noTs.removeValue(forKey: "ts")
        await s.add(noTs)
        assertIds(await s.peek(10), ["frac0001", "nots0001"])
    }
}

final class FileOutboxStoreTests: XCTestCase {

    private var dir: URL!
    private var file: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("af_outbox-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("outbox.jsonl")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func lines() throws -> [String] {
        try String(contentsOf: file, encoding: .utf8)
            .components(separatedBy: "\n")
            .filter { !$0.isEmpty }
    }

    func testPersistsAcrossInstancesAsJSONLines() async throws {
        let a = AFFileOutboxStore(url: file)
        await a.add(eventItem("aaaaaaaa1"))
        await a.add(eventItem("aaaaaaaa2"))
        XCTAssertEqual(try lines().count, 2)

        let b = AFFileOutboxStore(url: file)
        assertIds(await b.peek(10), ["aaaaaaaa1", "aaaaaaaa2"])
    }

    func testDeleteRewritesTheFileAtomicallyAndLeavesNoTempFile() async throws {
        let a = AFFileOutboxStore(url: file)
        await a.add(eventItem("aaaaaaaa1"))
        await a.add(eventItem("aaaaaaaa2"))
        await a.remove(["aaaaaaaa1"])
        XCTAssertEqual(try lines().count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path + ".tmp"))
        let reloaded = AFFileOutboxStore(url: file)
        assertIds(await reloaded.peek(10), ["aaaaaaaa2"])
    }

    func testSkipsCorruptLines() async throws {
        let ts = isoString(Date())
        let content = "{\"messageId\":\"aaaaaaaa1\",\"kind\":\"event\",\"ts\":\"\(ts)\",\"name\":\"e\"}\nnot json\n"
        try content.write(to: file, atomically: true, encoding: .utf8)
        let s = AFFileOutboxStore(url: file)
        let count = await s.count()
        XCTAssertEqual(count, 1)
    }

    func testConcurrentAddsKeepTheirOrder() async throws {
        let s = AFFileOutboxStore(url: file)
        let expected = (0..<20).map { "msg0000\($0)" }
        // Task start order is not guaranteed, so compare against the order the store accepted.
        await withTaskGroup(of: Void.self) { group in
            for id in expected {
                group.addTask { await s.add(eventItem(id)) }
            }
        }
        let accepted = ids(await s.peek(100))
        XCTAssertEqual(Set(accepted), Set(expected))
        XCTAssertEqual(accepted.count, 20)
        let reloaded = ids(await AFFileOutboxStore(url: file).peek(100))
        XCTAssertEqual(reloaded, accepted)
    }

    func testFileStoreAppliesTheSameEvictionRules() async throws {
        let s = AFFileOutboxStore(url: file, maxQueue: 2)
        await s.add(eventItem("id000001", kind: "identify"))
        await s.add(eventItem("ev000002"))
        await s.add(eventItem("ev000003")) // evicts ev000002
        assertIds(await s.peek(10), ["id000001", "ev000003"])
        XCTAssertEqual(try lines().count, 2)
    }
}
