import XCTest
@testable import AmazoflowSDK

final class AFPlatformDeviceInfoTests: XCTestCase {
    func testReadReportsZoneAndOffsetLikeDartSource() async {
        let info = await AFPlatformDeviceInfo().read()
        XCTAssertEqual(info.timezone, TimeZone.current.identifier)
        XCTAssertEqual(info.utcOffsetMinutes, TimeZone.current.secondsFromGMT() / 60)
    }

    #if !canImport(UIKit)
    func testReadLeavesUIKitFactsNilOffApple() async {
        let info = await AFPlatformDeviceInfo().read()
        XCTAssertNil(info.platform)
        XCTAssertNil(info.osVersion)
        XCTAssertNil(info.model)
        XCTAssertNil(info.darkMode)
        XCTAssertNil(info.textScale)
    }
    #endif

    #if canImport(UserNotifications)
    func testAuthorizationStatusesMapToDartStrings() {
        XCTAssertEqual(AFPlatformDeviceInfo.authorizationString(.notDetermined), "notDetermined")
        XCTAssertEqual(AFPlatformDeviceInfo.authorizationString(.denied), "denied")
        XCTAssertEqual(AFPlatformDeviceInfo.authorizationString(.authorized), "authorized")
        XCTAssertEqual(AFPlatformDeviceInfo.authorizationString(.provisional), "provisional")
    }
    #endif
}
