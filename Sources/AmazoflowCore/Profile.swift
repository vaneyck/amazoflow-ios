import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Port of profile.dart: the device profile builder, canonical JSON, hash and delta, the collector
// and the tracker that decides when `/devices` is called and which `profile` deltas are queued.

/// Device profile helpers (port of `buildProfile`, `canonicalJson`, `profileHash` and
/// `profileDelta`).
public enum AFProfile {

    /// Builds a device profile (schema `device-profile.schema.json`) with the M1 groups: `app`,
    /// `device`, `locale`, `notifications`, `push` and `environment`.
    ///
    /// Nil values and empty strings are omitted. A group with no keys is dropped. `app` always has
    /// `sdkVersion` and `sdkWrapper`. `push.provider` is `none` without a token, `fcm` with one.
    ///
    /// - Parameters:
    ///   - raw: The device facts.
    ///   - pushToken: The FCM token, or nil or empty when there is none.
    ///   - firstOpenAt: The ISO-8601 time of the first open, or nil.
    ///   - sdkWrapper: The wrapper name reported as `app.sdkWrapper`.
    public static func build(_ raw: AFRawDeviceInfo, pushToken: String?, firstOpenAt: String?,
                             sdkWrapper: String = "ios") -> AFJSON {
        var app = AFJSON()
        put(&app, "appId", raw.appId)
        put(&app, "appVersion", raw.appVersion)
        put(&app, "appBuild", raw.appBuild)
        app["sdkVersion"] = AFVersion.sdk
        app["sdkWrapper"] = sdkWrapper
        put(&app, "firstOpenAt", firstOpenAt)

        var device = AFJSON()
        put(&device, "platform", raw.platform)
        put(&device, "osVersion", raw.osVersion)
        put(&device, "manufacturer", raw.manufacturer)
        put(&device, "model", raw.model)

        var locale = AFJSON()
        put(&locale, "timezone", raw.timezone)
        put(&locale, "utcOffsetMinutes", raw.utcOffsetMinutes)
        if let first = raw.locales.first {
            locale["locale"] = first
            locale["languages"] = raw.locales
            // Dart `split('-')` keeps empty parts, so `components(separatedBy:)` is used here.
            let parts = first.components(separatedBy: "-")
            if parts.count > 1, let region = parts.last, region.utf16.count == 2 {
                locale["region"] = region.uppercased()
            }
        }

        var notifications = AFJSON()
        put(&notifications, "authorization", raw.notificationAuthorization)

        let hasToken = !(pushToken ?? "").isEmpty
        var push: AFJSON = ["provider": hasToken ? "fcm" : "none"]
        if hasToken, let token = pushToken {
            push["token"] = token
        }

        var environment = AFJSON()
        put(&environment, "darkMode", raw.darkMode)
        put(&environment, "textScale", raw.textScale)

        let groups: [(String, AFJSON)] = [
            ("app", app),
            ("device", device),
            ("locale", locale),
            ("notifications", notifications),
            ("push", push),
            ("environment", environment),
        ]
        var out = AFJSON()
        for (key, group) in groups where !group.isEmpty {
            out[key] = group
        }
        return out
    }

    /// Canonical JSON: object keys sorted (by UTF-16 code units, as in Dart), no whitespace.
    ///
    /// Strings are escaped the way Dart's `jsonEncode` escapes them. Booleans are recognised by
    /// their Objective-C type (`c`), so `NSNumber` values from `JSONSerialization` are handled the
    /// same on Darwin and Linux. Unknown values are written as `null`.
    public static func canonicalJSON(_ value: Any?) -> String {
        guard let value = value else { return "null" }
        if value is NSNull { return "null" }
        if let string = value as? String { return quoted(string) }
        if let number = value as? NSNumber { return numberText(number) }
        if let flag = value as? Bool { return flag ? "true" : "false" }
        if let object = value as? [String: Any] {
            let keys = object.keys.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
            let members = keys.map { quoted($0) + ":" + canonicalJSON(object[$0]) }
            return "{" + members.joined(separator: ",") + "}"
        }
        if let list = value as? [Any] {
            return "[" + list.map { canonicalJSON($0) }.joined(separator: ",") + "]"
        }
        return "null"
    }

    /// Stable 32-bit FNV-1a hash of the canonical JSON, as 8 lower-case hex digits.
    public static func hash(_ profile: AFJSON) -> String {
        var h: UInt32 = 0x811c_9dc5
        for byte in canonicalJSON(profile).utf8 {
            h ^= UInt32(byte)
            h = h &* 0x0100_0193
        }
        let hex = String(h, radix: 16)
        return String(repeating: "0", count: 8 - hex.count) + hex
    }

    /// The groups of `current` that differ from `previous`. A changed group is returned whole.
    /// Empty when nothing changed.
    public static func delta(previous: AFJSON, current: AFJSON) -> AFJSON {
        var out = AFJSON()
        for (key, value) in current where canonicalJSON(previous[key]) != canonicalJSON(value) {
            out[key] = value
        }
        return out
    }

    // MARK: - Helpers

    /// Stores `value` under `key` unless it is nil or an empty string.
    private static func put(_ object: inout AFJSON, _ key: String, _ value: Any?) {
        guard let value = value else { return }
        if let string = value as? String, string.isEmpty { return }
        object[key] = value
    }

    private static func numberText(_ number: NSNumber) -> String {
        let type = String(cString: number.objCType)
        if type == "c" || type == "B" {
            return number.boolValue ? "true" : "false"
        }
        if type == "f" || type == "d" {
            return "\(number.doubleValue)"
        }
        return "\(number.int64Value)"
    }

    /// Escapes a string as Dart's `jsonEncode` does: `"` and `\` are escaped, the control
    /// characters use their short escape or `\u00xx` with lower-case hex, and everything else is
    /// written as is.
    private static func quoted(_ string: String) -> String {
        var out = "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 {
                    let hex = String(scalar.value, radix: 16)
                    out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }
}

/// Reads the device profile through an `AFDeviceInfoSource` (port of `ProfileCollector`).
public final class AFProfileCollector {
    private let source: AFDeviceInfoSource
    private let sdkWrapper: String
    private let log: AFLog

    /// - Parameters:
    ///   - source: Where the device facts come from.
    ///   - sdkWrapper: Reported as `app.sdkWrapper`.
    ///   - log: Diagnostics sink. The source seam never throws, so nothing is logged today.
    public init(source: AFDeviceInfoSource, sdkWrapper: String = "ios", log: AFLog = AFLog()) {
        self.source = source
        self.sdkWrapper = sdkWrapper
        self.log = log
    }

    /// Reads the device and builds the profile now.
    public func collect(pushToken: String?, firstOpenAt: String?) async -> AFJSON {
        let raw = await source.read()
        return AFProfile.build(raw, pushToken: pushToken, firstOpenAt: firstOpenAt,
                               sdkWrapper: sdkWrapper)
    }
}

/// Tracks what the server knows about this device (port of `ProfileTracker`).
///
/// `ensureRegistered()` sends `/devices` before the first batch, and again when the hash changed
/// since the last registration. `refresh()` queues a `profile` item holding only the groups that
/// changed. The mutable state is guarded by a lock, so the properties can be set from any thread.
/// Calls are not serialised here, as in the Dart code: the core serialises them.
public final class AFProfileTracker {
    private let collector: AFProfileCollector
    private let initialHash: String?
    private let api: AFSyncAPI
    private let enqueueDelta: (AFJSON) async -> Void
    private let persist: (AFJSON, String) async -> Void
    private let log: AFLog

    private let lock = NSLock()
    private var pushTokenValue: String?
    private var firstOpenAtValue: String?
    private var lastSentValue: AFJSON?
    private var registeredValue = false

    /// - Parameters:
    ///   - collector: Builds the current profile.
    ///   - initialSent: The profile persisted by the last successful registration or delta, or nil.
    ///   - initialHash: The hash stored with `initialSent`, or nil.
    ///   - api: Sends `/devices`.
    ///   - enqueueDelta: Queues a `profile` item whose `set` is the given delta.
    ///   - persist: Stores `profile` and `profileHash` in the state.
    ///   - pushToken: The FCM token, or nil.
    ///   - firstOpenAt: The ISO-8601 time of the first open, or nil.
    ///   - log: Diagnostics sink.
    public init(collector: AFProfileCollector, initialSent: AFJSON?, initialHash: String?,
                api: AFSyncAPI,
                enqueueDelta: @escaping (AFJSON) async -> Void,
                persist: @escaping (AFJSON, String) async -> Void,
                pushToken: String?, firstOpenAt: String?, log: AFLog = AFLog()) {
        self.collector = collector
        self.initialHash = initialHash
        self.api = api
        self.enqueueDelta = enqueueDelta
        self.persist = persist
        self.log = log
        self.lastSentValue = initialSent
        self.pushTokenValue = pushToken
        self.firstOpenAtValue = firstOpenAt
    }

    /// The FCM token used in the profile. Nil or empty means `push.provider` is `none`.
    public var pushToken: String? {
        get { locked { pushTokenValue } }
        set { locked { pushTokenValue = newValue } }
    }

    /// The ISO-8601 time of the first open, used in `app.firstOpenAt`.
    public var firstOpenAt: String? {
        get { locked { firstOpenAtValue } }
        set { locked { firstOpenAtValue = newValue } }
    }

    /// True after a registration that succeeded or was rejected with 400, or after a skipped one.
    public var registered: Bool { locked { registeredValue } }

    /// The profile the server last received (or was persisted with), or nil.
    public var lastSent: AFJSON? { locked { lastSentValue } }

    /// Registers the device when needed. A no-op after the first success.
    ///
    /// Skips `/devices` when a profile was already sent and its hash equals the stored hash.
    /// Registration counts as done on `ok` and on `badRequest` (the batch then goes on without the
    /// profile). Other failures leave the tracker unregistered, so the next call tries again.
    public func ensureRegistered() async -> AFSendResult {
        if registered { return AFSendResult(.ok) }
        let current = await currentProfile()
        let hash = AFProfile.hash(current)
        if lastSent != nil && initialHash == hash {
            setRegistered()
            return AFSendResult(.ok)
        }
        let result = await api.registerDevice(current)
        if result.status == .ok || result.status == .badRequest {
            if result.status == .badRequest {
                log.d("/devices rejected the profile (400); continuing without it")
            }
            locked {
                registeredValue = true
                lastSentValue = current
            }
            await persist(current, hash)
        }
        return result
    }

    /// Re-reads the device and queues a delta when a group changed. Does nothing before
    /// registration, because registration reads the latest values.
    public func refresh() async {
        guard registered, lastSent != nil else { return }
        let current = await currentProfile()
        guard let previous = lastSent else { return }
        let delta = AFProfile.delta(previous: previous, current: current)
        if delta.isEmpty { return }
        locked { lastSentValue = current }
        await enqueueDelta(delta)
        await persist(current, AFProfile.hash(current))
    }

    // MARK: - Helpers

    private func currentProfile() async -> AFJSON {
        let (token, firstOpen) = locked { (pushTokenValue, firstOpenAtValue) }
        return await collector.collect(pushToken: token, firstOpenAt: firstOpen)
    }

    private func setRegistered() {
        locked { registeredValue = true }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
