import Foundation
import XCTest
@testable import AmazoflowCore

/// Port of test/uuid5_test.dart, plus v4 and SHA-1 checks.
final class UUIDTests: XCTestCase {
    private struct Vector {
        let nid: String
        let installationId: String
        let type: String
        let actionId: String
        let name: String
        let messageId: String
    }

    private func loadVectors() throws -> (namespace: String, vectors: [Vector]) {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "uuidv5", withExtension: "json",
                              subdirectory: "Fixtures/receipts"),
            "receipts/uuidv5.json is not bundled")
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let namespace = try XCTUnwrap(root["namespace"] as? String)
        let rows = try XCTUnwrap(root["vectors"] as? [[String: Any]])
        let vectors = try rows.map { row in
            Vector(
                nid: try XCTUnwrap(row["nid"] as? String),
                installationId: try XCTUnwrap(row["installationId"] as? String),
                type: try XCTUnwrap(row["type"] as? String),
                actionId: try XCTUnwrap(row["actionId"] as? String),
                name: try XCTUnwrap(row["name"] as? String),
                messageId: try XCTUnwrap(row["messageId"] as? String))
        }
        return (namespace, vectors)
    }

    // MARK: - uuidV5 group

    func testEveryFixtureVectorNameAndMessageId() throws {
        let (namespace, vectors) = try loadVectors()
        XCTAssertFalse(vectors.isEmpty)
        for v in vectors {
            XCTAssertEqual(try AFUUID.v5(namespace: namespace, name: v.name), v.messageId, v.name)
        }
    }

    func testEveryFixtureVectorReceiptMessageIdFromParts() throws {
        let (_, vectors) = try loadVectors()
        for v in vectors {
            let id = try AFUUID.receiptMessageId(nid: v.nid, installationId: v.installationId,
                                                 type: v.type, actionId: v.actionId)
            XCTAssertEqual(id, v.messageId, v.name)
        }
    }

    func testNameIsTheJoinedPartsWithEmptyActionIdWhenAbsent() throws {
        let (_, vectors) = try loadVectors()
        for v in vectors {
            let joined = [v.nid, v.installationId, v.type, v.actionId].joined(separator: "|")
            XCTAssertEqual(joined, v.name)
        }
    }

    func testReceiptMessageIdWithNoActionIdEqualsEmptyOne() throws {
        XCTAssertEqual(
            try AFUUID.receiptMessageId(nid: "n_x", installationId: "inst_1", type: "scheduled"),
            try AFUUID.receiptMessageId(nid: "n_x", installationId: "inst_1", type: "scheduled",
                                        actionId: ""))
    }

    func testReceiptNamespaceIsUUIDv5OfNamespaceURL() throws {
        XCTAssertEqual(
            try AFUUID.v5(namespace: "6ba7b811-9dad-11d1-80b4-00c04fd430c8",
                          name: "https://amazoflow.com/spec/sdk/receipt"),
            AFUUID.receiptNamespace)
        let (namespace, _) = try loadVectors()
        XCTAssertEqual(AFUUID.receiptNamespace, namespace)
    }

    func testMatchesRFC4122DNSExample() throws {
        XCTAssertEqual(
            try AFUUID.v5(namespace: "6ba7b810-9dad-11d1-80b4-00c04fd430c8", name: "python.org"),
            "886313e1-3b8a-5372-9b90-0c9aee199e5d")
    }

    /// Lengths 55, 56, 119 and 120 bytes cross the SHA-1 padding boundaries.
    func testSHA1PaddingBoundariesAndMultiBlockNames() throws {
        XCTAssertEqual(try AFUUID.v5(namespace: AFUUID.receiptNamespace,
                                     name: String(repeating: "x", count: 55)),
                       "e9455ab9-6ce4-5ea7-a41e-40acb3c5ccea")
        XCTAssertEqual(try AFUUID.v5(namespace: AFUUID.receiptNamespace,
                                     name: String(repeating: "x", count: 56)),
                       "aa5b1654-68e7-5068-b9dc-04c32d809b08")
        XCTAssertEqual(try AFUUID.v5(namespace: AFUUID.receiptNamespace,
                                     name: String(repeating: "y", count: 119)),
                       "23cef947-a6f5-564d-9e67-142df26fa989")
        XCTAssertEqual(try AFUUID.v5(namespace: AFUUID.receiptNamespace,
                                     name: String(repeating: "y", count: 120)),
                       "1af02cd7-063a-5332-97e9-762acd8bd192")
    }

    func testNonASCIINamesAreHashedAsUTF8() throws {
        XCTAssertEqual(
            try AFUUID.v5(namespace: AFUUID.receiptNamespace,
                          name: "n_abc|inst_é|opened|default"),
            "8d03ae7a-8a8b-5742-89f0-ef150b9b08ac")
    }

    func testVersionAndVariantBitsAreSet() throws {
        let id = Array(try AFUUID.v5(namespace: AFUUID.receiptNamespace, name: "anything"))
        XCTAssertEqual(id[14], "5")
        XCTAssertTrue("89ab".contains(id[19]))
    }

    func testRejectsNamespaceThatIsNotAUUID() {
        XCTAssertThrowsError(try AFUUID.v5(namespace: "not-a-uuid", name: "x")) { error in
            XCTAssertEqual(error as? AFError, .invalidArgument("namespace is not a UUID"))
        }
    }

    func testAcceptsNamespaceWithoutHyphens() throws {
        XCTAssertEqual(
            try AFUUID.v5(namespace: "6ba7b8109dad11d180b400c04fd430c8", name: "python.org"),
            "886313e1-3b8a-5372-9b90-0c9aee199e5d")
    }

    func testReceiptMessageIdRejectsPipeInAnyPart() {
        XCTAssertThrowsError(
            try AFUUID.receiptMessageId(nid: "n_a|b", installationId: "inst_1", type: "opened"))
        XCTAssertThrowsError(
            try AFUUID.receiptMessageId(nid: "n_a", installationId: "inst|1", type: "opened"))
        XCTAssertThrowsError(
            try AFUUID.receiptMessageId(nid: "n_a", installationId: "inst_1", type: "a|b"))
        XCTAssertThrowsError(
            try AFUUID.receiptMessageId(nid: "n_a", installationId: "inst_1", type: "opened",
                                        actionId: "x|y"))
    }

    func testSHA1OfKnownInputs() {
        // FIPS 180 examples.
        XCTAssertEqual(hex(AFUUID.sha1(Array("abc".utf8))),
                       "a9993e364706816aba3e25717850c26c9cd0d89d")
        XCTAssertEqual(hex(AFUUID.sha1([])),
                       "da39a3ee5e6b4b0d3255bfef95601890afd80709")
    }

    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - v4

    func testV4HasVersionAndVariantBitsAndCanonicalFormat() {
        let pattern = try! NSRegularExpression(
            pattern: "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
        for _ in 0..<200 {
            let id = AFUUID.v4()
            XCTAssertEqual(id.count, 36)
            let range = NSRange(id.startIndex..., in: id)
            XCTAssertNotNil(pattern.firstMatch(in: id, range: range), id)
        }
    }

    func testV4IsNotConstant() {
        XCTAssertNotEqual(AFUUID.v4(), AFUUID.v4())
    }
}
