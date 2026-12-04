import Foundation

/// Minimal logger gated by `debugLogging` (port of log.dart). Messages are prefixed with `[amazoflow] `.
public struct AFLog {
    /// When false, `d(_:)` does nothing.
    public let enabled: Bool
    private let sink: (String) -> Void

    /// - Parameters:
    ///   - enabled: whether messages are emitted.
    ///   - sink: receives each prefixed message. Defaults to `print`.
    public init(enabled: Bool = false, sink: ((String) -> Void)? = nil) {
        self.enabled = enabled
        self.sink = sink ?? { print($0) }
    }

    /// Emits a debug message when logging is enabled.
    public func d(_ message: String) {
        if enabled {
            sink("[amazoflow] " + message)
        }
    }
}
