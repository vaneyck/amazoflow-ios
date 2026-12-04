import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Frozen seams between the logic and the platform (docs/plans/native-port.md in
// vaneyck/amazoflow-flutter). Everything platform-specific enters through these, so the logic
// runs and is tested with fakes on any platform, Linux included.

/// A JSON object. Values are JSONSerialization-compatible: String, NSNumber/Int/Double/Bool,
/// NSNull, [Any], [String: Any].
public typealias AFJSON = [String: Any]

/// Source of the current time; injected so tests control it.
public typealias AFClock = @Sendable () -> Date

public let AFSystemClock: AFClock = { Date() }

public struct AFHTTPRequest {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data?
    public var timeout: TimeInterval

    public init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil,
                timeout: TimeInterval = 30) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

public struct AFHTTPResponse {
    public var status: Int
    /// Header names are lower-cased.
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// HTTP. Throws on network failure or timeout; any HTTP status (4xx and 5xx included) is
/// returned, not thrown.
public protocol AFHTTPTransport: Sendable {
    func send(_ request: AFHTTPRequest) async throws -> AFHTTPResponse
}

/// Small key-value state (installation id, user id, stored app version, ...).
public protocol AFStateStore: AnyObject {
    /// Returns the stored object, or an empty one when nothing usable is stored.
    func load() async -> AFJSON
    func save(_ state: AFJSON) async
}

/// Durable FIFO queue of wire items (JSON objects with at least `messageId`, `kind`, `ts`).
public protocol AFOutboxStore: AnyObject {
    /// Appends the item, evicting old items if the queue exceeds its limit.
    func add(_ item: AFJSON) async
    /// Returns up to `limit` of the oldest items, after dropping expired ones.
    func peek(_ limit: Int) async -> [AFJSON]
    func remove(_ messageIds: [String]) async
    func count() async -> Int
}

/// Raw facts about the app and the device. Every field is optional.
public struct AFRawDeviceInfo {
    public var appId: String?
    public var appVersion: String?
    public var appBuild: String?
    /// `ios` or `android`.
    public var platform: String?
    public var osVersion: String?
    public var manufacturer: String?
    public var model: String?
    /// IANA zone id.
    public var timezone: String?
    public var utcOffsetMinutes: Int?
    /// BCP 47 tags, most preferred first, e.g. `en-US`.
    public var locales: [String]
    /// `notDetermined|denied|provisional|authorized|ephemeral`.
    public var notificationAuthorization: String?
    public var darkMode: Bool?
    public var textScale: Double?

    public init(appId: String? = nil, appVersion: String? = nil, appBuild: String? = nil,
                platform: String? = nil, osVersion: String? = nil, manufacturer: String? = nil,
                model: String? = nil, timezone: String? = nil, utcOffsetMinutes: Int? = nil,
                locales: [String] = [], notificationAuthorization: String? = nil,
                darkMode: Bool? = nil, textScale: Double? = nil) {
        self.appId = appId
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.platform = platform
        self.osVersion = osVersion
        self.manufacturer = manufacturer
        self.model = model
        self.timezone = timezone
        self.utcOffsetMinutes = utcOffsetMinutes
        self.locales = locales
        self.notificationAuthorization = notificationAuthorization
        self.darkMode = darkMode
        self.textScale = textScale
    }
}

/// Reads device facts. Never throws: failures give an `AFRawDeviceInfo` with nil fields.
public protocol AFDeviceInfoSource: Sendable {
    func read() async -> AFRawDeviceInfo
}

/// The native pending notification events.
public protocol AFPendingEventSource: Sendable {
    /// Returns the pending events, oldest first, and clears them. Never fails.
    func drainPendingEvents() async -> [AFJSON]
}

public protocol AFCancellable {
    func cancel()
}

/// Schedules one-shot tasks; injected so tests can fire them by hand.
public protocol AFTimerFactory: Sendable {
    func schedule(after seconds: TimeInterval, _ fire: @escaping @Sendable () -> Void) -> AFCancellable
}

// MARK: - Sync API (implemented by AFSyncClient, used by AFSyncEngine and AFProfileTracker)

public enum AFSendStatus: Equatable {
    /// 2xx; for batches see `AFSendResult.results`.
    case ok
    /// Network error, 5xx, 429 or any other transient failure.
    case retry
    /// 401: bad or revoked key. The SDK pauses.
    case unauthorized
    /// 413: body too large. Send fewer items.
    case tooLarge
    /// 400: invalid body. Split the batch to find the culprit.
    case badRequest
}

public enum AFItemStatus: Equatable {
    case ok, duplicate, rejected, retry
}

public struct AFItemResult: Equatable {
    public var index: Int
    public var status: AFItemStatus
    public var code: String?

    public init(index: Int, status: AFItemStatus, code: String? = nil) {
        self.index = index
        self.status = status
        self.code = code
    }
}

public struct AFSendResult {
    public var status: AFSendStatus
    public var httpStatus: Int?
    public var results: [AFItemResult]
    /// Seconds. From the `Retry-After` header.
    public var retryAfter: TimeInterval?
    public var body: AFJSON?

    public init(_ status: AFSendStatus, httpStatus: Int? = nil, results: [AFItemResult] = [],
                retryAfter: TimeInterval? = nil, body: AFJSON? = nil) {
        self.status = status
        self.httpStatus = httpStatus
        self.results = results
        self.retryAfter = retryAfter
        self.body = body
    }
}

/// The two calls the engine and the profile tracker make. Never throws.
public protocol AFSyncAPI: Sendable {
    /// POST /devices with `{"profile": profile}`.
    func registerDevice(_ profile: AFJSON) async -> AFSendResult
    /// POST /batch.
    func sendBatch(_ items: [AFJSON]) async -> AFSendResult
}
