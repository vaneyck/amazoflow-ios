import XCTest
@testable import AmazoflowCore

final class OptionsTests: XCTestCase {
    func testDefaultsMatchDart() {
        let options = AmazoflowOptions()
        XCTAssertEqual(options.host, "https://amazoflow.com")
        XCTAssertEqual(options.flushInterval, 30)
        XCTAssertEqual(options.batchSize, 50)
        XCTAssertEqual(options.maxQueue, 10_000)
        XCTAssertTrue(options.autocaptureLifecycle)
        XCTAssertTrue(options.autocaptureScreens)
        XCTAssertFalse(options.debugLogging)
        XCTAssertTrue(options.enabled)
        XCTAssertNil(options.deepLinkAllowlist)
        XCTAssertEqual(options.sdkWrapper, "ios")
    }

    func testEveryFieldCanBeSet() {
        let allowlist = AFDeepLinkAllowlist(domains: ["amazoflow.com"], schemes: ["myapp"])
        let options = AmazoflowOptions(
            host: "http://localhost:8080",
            flushInterval: 5,
            batchSize: 10,
            maxQueue: 20,
            autocaptureLifecycle: false,
            autocaptureScreens: false,
            debugLogging: true,
            enabled: false,
            deepLinkAllowlist: allowlist,
            sdkWrapper: "flutter")
        XCTAssertEqual(options.host, "http://localhost:8080")
        XCTAssertEqual(options.flushInterval, 5)
        XCTAssertEqual(options.batchSize, 10)
        XCTAssertEqual(options.maxQueue, 20)
        XCTAssertFalse(options.autocaptureLifecycle)
        XCTAssertFalse(options.autocaptureScreens)
        XCTAssertTrue(options.debugLogging)
        XCTAssertFalse(options.enabled)
        XCTAssertEqual(options.deepLinkAllowlist, allowlist)
        XCTAssertEqual(options.sdkWrapper, "flutter")
    }

    func testDeepLinkAllowlistDefaultsToEmpty() {
        let allowlist = AFDeepLinkAllowlist()
        XCTAssertEqual(allowlist.domains, [])
        XCTAssertEqual(allowlist.schemes, [])
    }

    func testOptionsCanBeMutated() {
        var options = AmazoflowOptions()
        options.enabled = false
        XCTAssertNotEqual(options, AmazoflowOptions())
    }

    func testSDKVersionIsWireVersion() {
        XCTAssertEqual(AFVersion.sdk, "0.1.0")
    }

    func testLogIsSilentWhenDisabled() {
        var lines: [String] = []
        let log = AFLog(enabled: false, sink: { lines.append($0) })
        log.d("hidden")
        XCTAssertTrue(lines.isEmpty)
    }

    func testLogPrefixesMessagesWhenEnabled() {
        var lines: [String] = []
        let log = AFLog(enabled: true, sink: { lines.append($0) })
        log.d("flush 3 items")
        XCTAssertEqual(lines, ["[amazoflow] flush 3 items"])
    }

    func testLogDefaultsToDisabled() {
        var lines: [String] = []
        let log = AFLog(sink: { lines.append($0) })
        XCTAssertFalse(log.enabled)
        log.d("nothing")
        XCTAssertTrue(lines.isEmpty)
    }
}
