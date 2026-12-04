import Foundation
import XCTest
@testable import AmazoflowCore

final class ValidationTests: XCTestCase {
    // MARK: - eventName

    func testEventNameEmptyIsRejected() {
        XCTAssertEqual(AFValidation.eventName(""), "event name is empty")
    }

    func testEventNameLimitIs64() {
        XCTAssertNil(AFValidation.eventName(String(repeating: "a", count: 64)))
        XCTAssertEqual(AFValidation.eventName(String(repeating: "a", count: 65)),
                       "event name longer than 64 characters")
    }

    func testEventNameLengthCountsUTF16LikeDart() {
        // Dart String.length counts UTF-16 units: one emoji is two units.
        XCTAssertNil(AFValidation.eventName(String(repeating: "😀", count: 32)))
        XCTAssertNotNil(AFValidation.eventName(String(repeating: "😀", count: 33)))
    }

    // MARK: - properties

    func testNilPropertiesAreValid() {
        XCTAssertNil(AFValidation.properties(nil))
    }

    func testPropertiesLimitIs50Keys() {
        var ok: [String: Any] = [:]
        for i in 0..<50 { ok["k\(i)"] = i }
        XCTAssertNil(AFValidation.properties(ok))

        var tooMany = ok
        tooMany["extra"] = 1
        XCTAssertEqual(AFValidation.properties(tooMany), "more than 50 properties")
    }

    func testPropertiesAcceptJSONCompatibleValues() {
        let props: [String: Any] = [
            "null": NSNull(),
            "bool": true,
            "int": 3,
            "double": 2.5,
            "string": "x",
            "list": [1, "two", [3.0], NSNull()],
            "map": ["inner": ["deeper": false]],
        ]
        XCTAssertNil(AFValidation.properties(props))
    }

    func testPropertiesRejectNaNAndInfinity() {
        XCTAssertEqual(AFValidation.properties(["x": Double.nan]),
                       "property \"x\" is not JSON-compatible")
        XCTAssertEqual(AFValidation.properties(["x": Double.infinity]),
                       "property \"x\" is not JSON-compatible")
        XCTAssertEqual(AFValidation.properties(["list": [1, -Double.infinity]]),
                       "property \"list\" is not JSON-compatible")
    }

    func testPropertiesRejectNonJSONValues() {
        XCTAssertEqual(AFValidation.properties(["d": Date()]),
                       "property \"d\" is not JSON-compatible")
        XCTAssertEqual(AFValidation.properties(["d": Data([1])]),
                       "property \"d\" is not JSON-compatible")
    }

    func testPropertiesNestingDepthLimitIs8() {
        // A value at depth 0 may contain containers nested 8 deep; the 9th level fails.
        func nested(_ levels: Int) -> Any {
            var value: Any = "leaf"
            for _ in 0..<levels {
                value = ["next": value]
            }
            return value
        }
        XCTAssertNil(AFValidation.properties(["p": nested(8)]))
        XCTAssertEqual(AFValidation.properties(["p": nested(9)]),
                       "property \"p\" is not JSON-compatible")
    }

    // MARK: - userProperties

    func testUserPropertiesEmptyIsRejected() {
        XCTAssertEqual(AFValidation.userProperties([:]), "no properties")
    }

    func testUserPropertiesLimitIs50() {
        var props: [String: Any] = [:]
        for i in 0..<50 { props["k\(i)"] = "v" }
        XCTAssertNil(AFValidation.userProperties(props))
        props["extra"] = "v"
        XCTAssertEqual(AFValidation.userProperties(props), "more than 50 properties")
    }

    func testUserPropertiesAcceptScalarsOnly() {
        XCTAssertNil(AFValidation.userProperties([
            "a": NSNull(), "b": true, "c": 1, "d": 1.5, "e": "s",
        ]))
        XCTAssertEqual(AFValidation.userProperties(["list": [1]]),
                       "user property \"list\" is not a JSON scalar")
        XCTAssertEqual(AFValidation.userProperties(["map": ["a": 1]]),
                       "user property \"map\" is not a JSON scalar")
        XCTAssertEqual(AFValidation.userProperties(["n": Double.nan]),
                       "user property \"n\" is not a JSON scalar")
    }

    // MARK: - bool versus number

    func testBoolAndNumberStayDistinct() {
        // `1` is a number and `true` is a bool, even though Foundation bridges both to NSNumber.
        XCTAssertNil(AFValidation.userProperties(["one": 1]))
        XCTAssertNil(AFValidation.userProperties(["flag": true]))
        XCTAssertNil(AFValidation.userProperties(["flag": NSNumber(value: true)]))
        XCTAssertNil(AFValidation.userProperties(["one": NSNumber(value: 1)]))
        XCTAssertNil(AFValidation.properties(["one": NSNumber(value: 1), "flag": NSNumber(value: true)]))
    }

    // MARK: - userId

    func testUserIdRules() {
        XCTAssertEqual(AFValidation.userId(""), "userId is empty")
        XCTAssertNil(AFValidation.userId(String(repeating: "u", count: 256)))
        XCTAssertEqual(AFValidation.userId(String(repeating: "u", count: 257)),
                       "userId longer than 256 characters")
        XCTAssertEqual(AFValidation.userId("a/b"), "userId contains \"/\"")
        XCTAssertNil(AFValidation.userId("user-42@example.com"))
    }

    // MARK: - filterTraits

    func testFilterTraitsKeepsOnlyKnownNonEmptyStrings() {
        let traits: [String: Any] = [
            "email": "a@b.c",
            "name": "",
            "photoUrl": "https://x/y.png",
            "phone": "123",
            "age": 3,
        ]
        let out = AFValidation.filterTraits(traits)
        XCTAssertEqual(out?.count, 2)
        XCTAssertEqual(out?["email"] as? String, "a@b.c")
        XCTAssertEqual(out?["photoUrl"] as? String, "https://x/y.png")
        XCTAssertNil(out?["name"])
        XCTAssertNil(out?["phone"])
    }

    func testFilterTraitsNilWhenNothingSurvives() {
        XCTAssertNil(AFValidation.filterTraits(nil))
        XCTAssertNil(AFValidation.filterTraits([:]))
        XCTAssertNil(AFValidation.filterTraits(["name": "", "email": 5]))
    }
}
