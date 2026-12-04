import XCTest
@testable import AmazoflowSDK

final class ExportsTests: XCTestCase {
    func testCoreTypesAreReexported() {
        // Visible through `import AmazoflowSDK` alone (the @_exported import).
        XCTAssertEqual(AFPayload.supportedVersion, 1)
        XCTAssertEqual(AFDeepLinkAllowlist().domains, [])
    }
}
