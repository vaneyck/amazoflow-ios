import Foundation

/// Deep-link allowlist, shaped like `/config.deepLinks` (port of `DeepLinkAllowlist`).
public struct AFDeepLinkAllowlist: Equatable, Sendable {
    /// Hosts. A link is allowed when its host equals an entry or is a subdomain of one.
    public var domains: [String]
    /// Custom URL schemes, without `://`.
    public var schemes: [String]

    public init(domains: [String] = [], schemes: [String] = []) {
        self.domains = domains
        self.schemes = schemes
    }
}

/// Configuration for `Amazoflow.initialize` (port of `AmazoflowOptions`).
public struct AmazoflowOptions: Equatable, Sendable {
    /// Base host, without the `/api/sdk/v1` suffix. Overridable for local testing.
    public var host: String
    /// Seconds between flushes of queued items while the app runs.
    public var flushInterval: TimeInterval
    /// Number of queued items that triggers a flush.
    public var batchSize: Int
    /// Maximum number of items kept on disk. The oldest non-identify items are evicted first.
    public var maxQueue: Int
    /// Sends `app_installed`, `app_updated`, `app_open`, `session_start` and `session_end`.
    public var autocaptureLifecycle: Bool
    /// Sends `screen_view` events for screens shown through the SDK.
    public var autocaptureScreens: Bool
    /// Emits SDK diagnostics through `AFLog`.
    public var debugLogging: Bool
    /// When false, the SDK does nothing and sends nothing.
    public var enabled: Bool
    /// Host override for the deep-link allowlist. When set, it replaces the allowlist cached from
    /// `/config` (domains and schemes together).
    public var deepLinkAllowlist: AFDeepLinkAllowlist?
    /// Wrapper name reported as `sdk.wrapper` and profile `app.sdkWrapper`. Internal: the Flutter
    /// plugin sets `flutter`.
    public var sdkWrapper: String

    public init(host: String = "https://amazoflow.com",
                flushInterval: TimeInterval = 30,
                batchSize: Int = 50,
                maxQueue: Int = 10_000,
                autocaptureLifecycle: Bool = true,
                autocaptureScreens: Bool = true,
                debugLogging: Bool = false,
                enabled: Bool = true,
                deepLinkAllowlist: AFDeepLinkAllowlist? = nil,
                sdkWrapper: String = "ios") {
        self.host = host
        self.flushInterval = flushInterval
        self.batchSize = batchSize
        self.maxQueue = maxQueue
        self.autocaptureLifecycle = autocaptureLifecycle
        self.autocaptureScreens = autocaptureScreens
        self.debugLogging = debugLogging
        self.enabled = enabled
        self.deepLinkAllowlist = deepLinkAllowlist
        self.sdkWrapper = sdkWrapper
    }
}
