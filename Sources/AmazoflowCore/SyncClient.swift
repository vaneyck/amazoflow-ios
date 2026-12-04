import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CoreFoundation)
import CoreFoundation
#endif

/// Exponential backoff with jitter: 1 s doubling up to 10 min (port of `Backoff` in sync_client.dart).
///
/// The delay lies in `[cap / 2, cap]` where `cap = min(max, base * 2^attempt)`. A server supplied
/// `Retry-After` wins when it is longer. Milliseconds are rounded as in Dart.
public struct AFBackoff {
    private let randomUnit: () -> Double
    private let base: TimeInterval
    private let maximum: TimeInterval

    /// Number of delays handed out since the last `reset()`.
    public private(set) var attempt: Int = 0

    /// - Parameters:
    ///   - randomUnit: Returns a value in `[0, 1)`. Injected so tests are deterministic.
    ///   - base: First delay, in seconds.
    ///   - max: Upper bound of the cap, in seconds.
    public init(randomUnit: @escaping () -> Double = { Double.random(in: 0..<1) },
                base: TimeInterval = 1, max: TimeInterval = 600) {
        self.randomUnit = randomUnit
        self.base = base
        self.maximum = max
    }

    /// The delay before the next try, in seconds, and advances the attempt counter.
    /// - Parameter retryAfter: Server supplied delay in seconds; returned instead when longer.
    public mutating func next(retryAfter: TimeInterval? = nil) -> TimeInterval {
        let capMs = min(maximum * 1000, base * 1000 * Double(1 << min(attempt, 20)))
        attempt += 1
        let jitteredMs = (capMs / 2 + randomUnit() * capMs / 2).rounded()
        let jittered = jitteredMs / 1000
        if let retryAfter = retryAfter, retryAfter > jittered {
            return retryAfter
        }
        return jittered
    }

    /// Starts the schedule again from `base`.
    public mutating func reset() {
        attempt = 0
    }
}

/// Parses a `Retry-After` header value (port of `parseRetryAfter` in sync_client.dart).
///
/// Accepts integer seconds (negative values become 0) or an HTTP date (IMF-fixdate, RFC 850 or
/// asctime form). A date in the past gives 0. Returns nil for anything else.
/// - Parameters:
///   - value: The raw header value, or nil when the header is absent.
///   - now: The current time, used for HTTP dates.
public func afParseRetryAfter(_ value: String?, now: Date) -> TimeInterval? {
    guard let value = value else { return nil }
    if let seconds = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)) {
        return TimeInterval(max(0, seconds))
    }
    guard let date = afParseHTTPDate(value) else { return nil }
    let delta = date.timeIntervalSince(now)
    return delta < 0 ? 0 : delta
}

/// Parses the three HTTP-date forms (RFC 7231 section 7.1.1.1). Returns nil on any mismatch.
private func afParseHTTPDate(_ value: String) -> Date? {
    let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
                  "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    let parts = value.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
    let day: Int?
    let monthName: String?
    let year: Int?
    let clockText: String
    if parts.count == 6, parts[0].hasSuffix(","), parts[5] == "GMT", parts[3].count == 4 {
        // Sun, 06 Nov 1994 08:49:37 GMT
        day = Int(parts[1]); monthName = parts[2]; year = Int(parts[3]); clockText = parts[4]
    } else if parts.count == 4, parts[0].hasSuffix(","), parts[3] == "GMT" {
        // Sunday, 06-Nov-94 08:49:37 GMT
        let dateParts = parts[1].split(separator: "-").map(String.init)
        guard dateParts.count == 3, dateParts[2].count == 2 else { return nil }
        day = Int(dateParts[0]); monthName = dateParts[1]
        year = Int(dateParts[2]).map { $0 < 70 ? 2000 + $0 : 1900 + $0 }
        clockText = parts[2]
    } else if parts.count == 5 {
        // Sun Nov  6 08:49:37 1994 (asctime, always GMT)
        day = Int(parts[2]); monthName = parts[1]; year = Int(parts[4]); clockText = parts[3]
    } else {
        return nil
    }
    guard let dayValue = day, let yearValue = year, let name = monthName,
          let monthIndex = months.firstIndex(of: name) else {
        return nil
    }
    let clockParts = clockText.split(separator: ":").map(String.init)
    guard clockParts.count == 3, clockParts.allSatisfy({ $0.count == 2 }),
          let hour = Int(clockParts[0]), let minute = Int(clockParts[1]),
          let second = Int(clockParts[2]) else {
        return nil
    }
    func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
    let iso = "\(yearValue)-\(two(monthIndex + 1))-\(two(dayValue))T"
        + "\(two(hour)):\(two(minute)):\(two(second)).000Z"
    return AFISO8601.parse(iso)
}

/// HTTP client for the AmazoFlow SDK wire API (port of `SyncClient` in sync_client.dart).
///
/// Never throws: network failures and undecodable bodies come back as an `AFSendResult`.
public final class AFSyncClient: AFSyncAPI {
    /// Base URL, for example `https://amazoflow.com`. A trailing slash is removed.
    public let host: String
    /// Sent as `Authorization: Bearer <key>`.
    public let publishableKey: String
    /// Sent as `X-AF-Installation` and in every batch body.
    public let installationId: String
    /// Whether batch bodies are gzip encoded.
    public let gzip: Bool
    /// Per-request timeout, in seconds.
    public let timeout: TimeInterval

    private let transport: AFHTTPTransport
    private let clock: AFClock
    private let sdkWrapper: String
    private let log: SyncClientLog

    /// - Parameters:
    ///   - host: Base URL of the API host.
    ///   - publishableKey: The publishable key.
    ///   - installationId: The installation id.
    ///   - transport: Performs the HTTP calls.
    ///   - clock: Source of `sentAt` and of `Retry-After` dates.
    ///   - gzip: Gzip batch bodies (`Content-Encoding: gzip`).
    ///   - timeout: Per-request timeout, in seconds.
    ///   - sdkWrapper: Value of `sdk.wrapper` (`ios`, or `flutter` from the Flutter plugin).
    ///   - log: Debug logger.
    public init(host: String, publishableKey: String, installationId: String,
                transport: AFHTTPTransport, clock: @escaping AFClock = AFSystemClock,
                gzip: Bool = true, timeout: TimeInterval = 30, sdkWrapper: String = "ios",
                log: AFLog = AFLog()) {
        self.host = host
        self.publishableKey = publishableKey
        self.installationId = installationId
        self.transport = transport
        self.clock = clock
        self.gzip = gzip
        self.timeout = timeout
        self.sdkWrapper = sdkWrapper
        self.log = SyncClientLog(log: log)
    }

    /// POST `/devices` with `{"profile": profile}`, sent uncompressed.
    public func registerDevice(_ profile: AFJSON) async -> AFSendResult {
        let payload: AFJSON = ["profile": profile]
        guard let body = encodeJSON(payload) else {
            log.d("POST /devices failed: profile is not JSON")
            return AFSendResult(.retry)
        }
        return await post("/devices", body: body, gzipped: false)
    }

    /// POST `/batch`. On 2xx the per-item `results` are parsed into the returned value.
    public func sendBatch(_ items: [AFJSON]) async -> AFSendResult {
        let payload: AFJSON = [
            "sentAt": AFISO8601.string(clock()),
            "installationId": installationId,
            "sdk": ["v": AFVersion.sdk, "wrapper": sdkWrapper],
            "items": items,
        ]
        guard let raw = encodeJSON(payload) else {
            log.d("POST /batch failed: items are not JSON")
            return AFSendResult(.retry)
        }
        let body = gzip ? AFGzip.encode(raw) : raw
        let result = await post("/batch", body: body, gzipped: gzip)
        if result.status != .ok { return result }
        guard let parsed = parseResults(result.body) else {
            // Dart throws here (a non-string `code`) and the engine treats that as a retry.
            return AFSendResult(.retry, httpStatus: result.httpStatus, body: result.body)
        }
        return AFSendResult(.ok, httpStatus: result.httpStatus, results: parsed, body: result.body)
    }

    private func uri(_ path: String) -> URL? {
        let base = host.hasSuffix("/") ? String(host.dropLast()) : host
        return URL(string: base + "/api/sdk/v1" + path)
    }

    private func headers(gzipped: Bool) -> [String: String] {
        var result = [
            "Authorization": "Bearer \(publishableKey)",
            "X-AF-Installation": installationId,
            "Content-Type": "application/json",
        ]
        if gzipped { result["Content-Encoding"] = "gzip" }
        return result
    }

    private func encodeJSON(_ object: AFJSON) -> Data? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Parses `results`. Entries without an integer `i` are skipped, as in Dart. Returns nil when a
    /// `code` is present but is not a string.
    private func parseResults(_ body: AFJSON?) -> [AFItemResult]? {
        guard let raw = body?["results"] as? [Any] else { return [] }
        var out: [AFItemResult] = []
        for entry in raw {
            guard let row = entry as? [String: Any], let index = afJSONInteger(row["i"]) else {
                continue
            }
            let status: AFItemStatus
            switch row["status"] as? String {
            case "ok": status = .ok
            case "duplicate": status = .duplicate
            case "rejected": status = .rejected
            default: status = .retry
            }
            var code: String?
            if let rawCode = row["code"], !(rawCode is NSNull) {
                guard let text = rawCode as? String else { return nil }
                code = text
            }
            out.append(AFItemResult(index: index, status: status, code: code))
        }
        return out
    }

    private func post(_ path: String, body: Data, gzipped: Bool) async -> AFSendResult {
        let response: AFHTTPResponse
        do {
            guard let url = uri(path) else {
                throw URLError(.badURL)
            }
            let request = AFHTTPRequest(method: "POST", url: url,
                                        headers: headers(gzipped: gzipped),
                                        body: body, timeout: timeout)
            response = try await transport.send(request)
        } catch {
            log.d("POST \(path) failed: \(error)")
            return AFSendResult(.retry)
        }

        let code = response.status
        let json = decodeObject(response.body)
        let retryAfter = afParseRetryAfter(retryAfterHeader(response.headers), now: clock())

        if (200..<300).contains(code) {
            return AFSendResult(.ok, httpStatus: code, body: json)
        }
        let errorText = (json?["error"] as? String) ?? ""
        log.d("POST \(path) -> \(code) \(errorText)")
        let status: AFSendStatus
        switch code {
        case 401: status = .unauthorized
        case 413: status = .tooLarge
        case 400: status = .badRequest
        default: status = .retry
        }
        return AFSendResult(status, httpStatus: code, retryAfter: retryAfter, body: json)
    }

    private func decodeObject(_ data: Data) -> AFJSON? {
        guard !data.isEmpty,
              let decoded = try? JSONSerialization.jsonObject(with: data),
              let object = decoded as? [String: Any] else {
            return nil
        }
        return object
    }

    /// Header lookup that does not depend on the case the transport used.
    private func retryAfterHeader(_ headers: [String: String]) -> String? {
        if let value = headers["retry-after"] { return value }
        return headers.first { $0.key.lowercased() == "retry-after" }?.value
    }
}

/// Carries the debug logger into the Sendable client. `AFLog` is an immutable value whose sink is
/// fixed at construction, so sharing it across threads is safe.
private struct SyncClientLog: @unchecked Sendable {
    let log: AFLog

    func d(_ message: String) {
        log.d(message)
    }
}

/// Integer value of a decoded JSON number, or nil. Booleans and non-integral numbers are not
/// integers (Dart `is int`).
func afJSONInteger(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber, !afIsJSONBoolean(number) else { return nil }
    let double = number.doubleValue
    guard double.isFinite, double == double.rounded(.towardZero),
          abs(double) <= 9.0e15 else {
        return nil
    }
    return Int(double)
}

/// True when a decoded JSON value is `true` or `false`.
private func afIsJSONBoolean(_ number: NSNumber) -> Bool {
    return CFGetTypeID(number) == CFBooleanGetTypeID()
}
