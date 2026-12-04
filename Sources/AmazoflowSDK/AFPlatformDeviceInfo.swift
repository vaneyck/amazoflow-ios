import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(UIKit)
import UIKit
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

/// Production `AFDeviceInfoSource` (port of `PlatformDeviceInfoSource` in device_info_source.dart).
///
/// Collects the same facts as the Dart source: app id, version and build from the bundle; platform,
/// OS version, manufacturer and model identifier; the IANA zone and UTC offset; the locales; the
/// notification authorization string; dark mode and text scale.
///
/// Never throws. A fact that cannot be read is nil. UIKit and UserNotifications facts are only read
/// where those frameworks exist, so this type also compiles on Linux (with those fields nil).
public struct AFPlatformDeviceInfo: AFDeviceInfoSource {
    public init() {}

    public func read() async -> AFRawDeviceInfo {
        let info = Bundle.main.infoDictionary
        let zone = TimeZone.current

        #if canImport(UIKit)
        let ui = await AFMainThread.run { AFPlatformDeviceInfo.uiFacts() }
        #else
        let ui = AFUIFacts()
        #endif

        let authorization = await AFPlatformDeviceInfo.notificationAuthorization()

        return AFRawDeviceInfo(
            appId: Bundle.main.bundleIdentifier,
            appVersion: info?["CFBundleShortVersionString"] as? String,
            appBuild: info?["CFBundleVersion"] as? String,
            platform: ui.platform,
            osVersion: ui.osVersion,
            manufacturer: ui.manufacturer,
            model: ui.model,
            timezone: zone.identifier,
            utcOffsetMinutes: zone.secondsFromGMT() / 60,
            locales: Locale.preferredLanguages,
            notificationAuthorization: authorization,
            darkMode: ui.darkMode,
            textScale: ui.textScale)
    }

    /// Facts that need UIKit. Filled on the main thread.
    struct AFUIFacts {
        var platform: String? = nil
        var osVersion: String? = nil
        var manufacturer: String? = nil
        var model: String? = nil
        var darkMode: Bool? = nil
        var textScale: Double? = nil
    }

    #if canImport(UIKit)
    /// Reads UIKit facts. Must run on the main thread.
    static func uiFacts() -> AFUIFacts {
        let device = UIDevice.current
        var facts = AFUIFacts()
        facts.platform = "ios"
        facts.osVersion = device.systemVersion
        facts.manufacturer = "Apple"
        facts.model = machineIdentifier()
        // Screen-level style. Approximates Dart's platformBrightness (no window scene lookup, which
        // would need UIApplication.shared and is not available in app extensions).
        facts.darkMode = UIScreen.main.traitCollection.userInterfaceStyle == .dark
        // Dart's textScaleFactor is the body font size relative to the default (17 pt at size "Large").
        facts.textScale = Double(UIFont.preferredFont(forTextStyle: .body).pointSize) / 17.0
        return facts
    }

    /// The hardware identifier (`utsname.machine`, e.g. `iPhone15,2`), as Dart's `iosInfo.utsname.machine`.
    static func machineIdentifier() -> String? {
        var systemInfo = utsname()
        guard uname(&systemInfo) == 0 else { return nil }
        let capacity = MemoryLayout.size(ofValue: systemInfo.machine)
        return withUnsafePointer(to: &systemInfo.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { String(cString: $0) }
        }
    }
    #endif

    /// True in a real app or app extension process, where UserNotifications can be used.
    static var runsInAppBundle: Bool {
        let ext = Bundle.main.bundleURL.pathExtension
        return ext == "app" || ext == "appex"
    }

    /// The authorization string Dart expects: `notDetermined|denied|provisional|authorized|ephemeral`.
    /// Nil where UserNotifications does not exist.
    static func notificationAuthorization() async -> String? {
        #if canImport(UserNotifications)
        // UNUserNotificationCenter.current() traps outside an app bundle (for example `swift test`
        // on macOS), so report nil there.
        guard AFPlatformDeviceInfo.runsInAppBundle else { return nil }
        return await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: authorizationString(settings.authorizationStatus))
            }
        }
        #else
        return nil
        #endif
    }

    #if canImport(UserNotifications)
    /// Maps `UNAuthorizationStatus` to the Dart strings. `ephemeral` is iOS 14+ and is guarded.
    static func authorizationString(_ status: UNAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "notDetermined"
        case .denied: return "denied"
        case .authorized: return "authorized"
        case .provisional: return "provisional"
        default:
            #if os(iOS)
            if #available(iOS 14.0, *), status == .ephemeral {
                return "ephemeral"
            }
            #endif
            return "notDetermined"
        }
    }
    #endif
}

#if canImport(UIKit)
/// Runs a block on the main thread and returns its result. Runs it inline when already on main.
enum AFMainThread {
    static func run<T>(_ body: @escaping () -> T) async -> T {
        if Thread.isMainThread {
            return body()
        }
        return await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume(returning: body())
            }
        }
    }
}
#endif
