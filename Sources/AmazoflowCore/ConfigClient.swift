import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Port of config_client.dart: `GET /config` with ETag caching in the state store.

/// App identity from `/config.app` (port of `AppInfo`).
public struct AFAppInfo: Equatable, Sendable {
    public var id: String
    public var name: String
    public var iosBundleId: String?
    public var androidPackage: String?

    /// - Parameters:
    ///   - id: The app id (`app_...`).
    ///   - name: The display name.
    ///   - iosBundleId: The iOS bundle id, if the app has one.
    ///   - androidPackage: The Android package name, if the app has one.
    public init(id: String, name: String, iosBundleId: String? = nil, androidPackage: String? = nil) {
        self.id = id
        self.name = name
        self.iosBundleId = iosBundleId
        self.androidPackage = androidPackage
    }
}

/// A parsed `GET /config` body (contract section 7; port of `RemoteConfig`).
public struct AFRemoteConfig {
    /// Allowed deep-link hosts and schemes from `/config.deepLinks`.
    public var deepLinks: AFDeepLinkAllowlist
    /// `/config.app`, when it has a string `id` and `name`.
    public var app: AFAppInfo?
    /// The full decoded body.
    public var raw: AFJSON

    /// - Parameters:
    ///   - deepLinks: The allowlist. Empty by default, which allows nothing.
    ///   - app: The app identity, if any.
    ///   - raw: The decoded body.
    public init(deepLinks: AFDeepLinkAllowlist = AFDeepLinkAllowlist(), app: AFAppInfo? = nil,
                raw: AFJSON = [:]) {
        self.deepLinks = deepLinks
        self.app = app
        self.raw = raw
    }

    /// Parses a `/config` body. An absent `deepLinks` means nothing is allowed. Non-string
    /// entries are skipped, and a wrongly typed `iosBundleId` or `androidPackage` reads as nil.
    public static func fromJSON(_ json: AFJSON) -> AFRemoteConfig {
        let links = json["deepLinks"] as? [String: Any]
        let deepLinks = AFDeepLinkAllowlist(domains: strings(links?["domains"]),
                                            schemes: strings(links?["schemes"]))
        var app: AFAppInfo?
        if let object = json["app"] as? [String: Any],
           let id = object["id"] as? String,
           let name = object["name"] as? String {
            app = AFAppInfo(id: id, name: name,
                            iosBundleId: object["iosBundleId"] as? String,
                            androidPackage: object["androidPackage"] as? String)
        }
        return AFRemoteConfig(deepLinks: deepLinks, app: app, raw: json)
    }

    private static func strings(_ value: Any?) -> [String] {
        guard let list = value as? [Any] else { return [] }
        return list.compactMap { $0 as? String }
    }
}

/// Fetches `GET /config` with `If-None-Match` and keeps the last body and ETag in the state store
/// under `remoteConfig`. Offline, on errors and on 304 it serves the cache (port of `ConfigClient`).
public final class AFConfigClient {
    /// State key holding `{etag, body}` of the last 200 response.
    public static let stateKey = "remoteConfig"

    /// Base host, without the `/api/sdk/v1` suffix.
    public let host: String
    /// The publishable key, sent as a bearer token.
    public let publishableKey: String
    /// The installation id, sent as `X-AF-Installation`.
    public let installationId: String

    private let store: AFStateStore
    private let deepLinkAllowlistOverride: AFDeepLinkAllowlist?
    private let transport: AFHTTPTransport
    private let timeout: TimeInterval
    private let log: AFLog

    private let lock = NSLock()
    private var currentValue: AFRemoteConfig?

    private struct CachedConfig {
        let etag: String?
        let config: AFRemoteConfig
    }

    /// - Parameters:
    ///   - host: Base host, e.g. `https://amazoflow.com`.
    ///   - publishableKey: Sent as `Authorization: Bearer`.
    ///   - installationId: Sent as `X-AF-Installation`.
    ///   - store: Holds the cached config under `remoteConfig`.
    ///   - deepLinkAllowlist: Host override. When set it replaces the cached allowlist as a whole.
    ///   - transport: Performs the HTTP request.
    ///   - timeout: Seconds before the request is abandoned.
    ///   - log: Diagnostics sink.
    public init(host: String, publishableKey: String, installationId: String, store: AFStateStore,
                deepLinkAllowlist: AFDeepLinkAllowlist? = nil, transport: AFHTTPTransport,
                timeout: TimeInterval = 10, log: AFLog = AFLog()) {
        self.host = host
        self.publishableKey = publishableKey
        self.installationId = installationId
        self.store = store
        self.deepLinkAllowlistOverride = deepLinkAllowlist
        self.transport = transport
        self.timeout = timeout
        self.log = log
    }

    /// The config last served by `fetch()` or `loadCached()`, or nil.
    public var current: AFRemoteConfig? {
        locked { currentValue }
    }

    /// The allowlist in force: the host override if set, else the cached `/config.deepLinks`.
    /// Nil while no config is known.
    public var deepLinks: AFDeepLinkAllowlist? {
        deepLinkAllowlistOverride ?? current?.deepLinks
    }

    /// `/config.app`, or nil while no config is known.
    public var app: AFAppInfo? {
        current?.app
    }

    /// Serves the cached config without touching the network.
    public func loadCached() async -> AFRemoteConfig? {
        if let cached = await readCache() {
            _ = setCurrent(cached.config)
        }
        return current
    }

    /// Fetches `/config`.
    ///
    /// Returns the new config on 200, the cached one on 304, and the cached one on any failure
    /// (transport error, timeout, non-200, malformed body). Returns nil only when nothing is
    /// cached and nothing was fetched earlier in this client.
    public func fetch() async -> AFRemoteConfig? {
        let cached = await readCache()
        var headers = [
            "Authorization": "Bearer " + publishableKey,
            "X-AF-Installation": installationId,
        ]
        if let etag = cached?.etag {
            headers["If-None-Match"] = etag
        }

        guard let url = configURL() else {
            log.d("GET /config: host is not a valid URL")
            return serveCached(cached)
        }

        let response: AFHTTPResponse
        do {
            response = try await transport.send(
                AFHTTPRequest(method: "GET", url: url, headers: headers, timeout: timeout))
        } catch {
            log.d("GET /config failed: \(error)")
            return serveCached(cached)
        }

        if response.status == 304 {
            if let cached = cached {
                return setCurrent(cached.config)
            }
            log.d("GET /config 304 without a cached body")
            return serveCached(cached)
        }
        if response.status != 200 {
            log.d("GET /config -> \(response.status)")
            return serveCached(cached)
        }

        guard let decoded = try? JSONSerialization.jsonObject(with: response.body),
              let body = decoded as? [String: Any] else {
            log.d("GET /config body unreadable")
            return serveCached(cached)
        }

        let etag = headerValue(response.headers, name: "etag")
        let config = AFRemoteConfig.fromJSON(body)
        await writeCache(etag: etag, body: body)
        return setCurrent(config)
    }

    // MARK: - Helpers

    private func configURL() -> URL? {
        let base = host.hasSuffix("/") ? String(host.dropLast()) : host
        return URL(string: base + "/api/sdk/v1/config")
    }

    private func headerValue(_ headers: [String: String], name: String) -> String? {
        headers.first(where: { $0.key.lowercased() == name })?.value
    }

    private func setCurrent(_ config: AFRemoteConfig) -> AFRemoteConfig? {
        locked { currentValue = config }
        return config
    }

    private func serveCached(_ cached: CachedConfig?) -> AFRemoteConfig? {
        if let cached = cached {
            return setCurrent(cached.config)
        }
        return current
    }

    private func readCache() async -> CachedConfig? {
        let state = await store.load()
        guard let raw = state[AFConfigClient.stateKey] as? [String: Any],
              let body = raw["body"] as? [String: Any] else {
            return nil
        }
        return CachedConfig(etag: raw["etag"] as? String,
                            config: AFRemoteConfig.fromJSON(body))
    }

    private func writeCache(etag: String?, body: AFJSON) async {
        var state = await store.load()
        let etagValue: Any
        if let etag = etag {
            etagValue = etag
        } else {
            etagValue = NSNull()
        }
        state[AFConfigClient.stateKey] = ["etag": etagValue, "body": body] as [String: Any]
        await store.save(state)
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
