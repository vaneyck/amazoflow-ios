import XCTest
@testable import AmazoflowCore

final class SeamsTests: XCTestCase {
    func testRawDeviceInfoDefaultsAreEmpty() {
        let raw = AFRawDeviceInfo()
        XCTAssertNil(raw.appId)
        XCTAssertTrue(raw.locales.isEmpty)
    }

    func testFixturesAreBundled() throws {
        let url = Bundle.module.url(forResource: "Fixtures", withExtension: nil)
        XCTAssertNotNil(url)
    }
}
