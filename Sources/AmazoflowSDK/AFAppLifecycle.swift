import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Forwards app foreground and background transitions (port of the Dart `AppLifecycleListener` in
/// runtime.dart: `onResume` maps to `didBecomeActive`, `onPause` to `didEnterBackground`).
///
/// Installed once. The handlers are called on the main thread, and the facade moves them onto its
/// ordered call path, so they never run out of order with `identify`, `track` and the others.
/// Without UIKit (Linux, macOS) this does nothing.
enum AFAppLifecycle {
    private static let lock = NSLock()
    private static var installed = false

    /// - Parameters:
    ///   - onForeground: The app became active.
    ///   - onBackground: The app entered the background.
    static func install(onForeground: @escaping @Sendable () -> Void,
                        onBackground: @escaping @Sendable () -> Void) {
        #if canImport(UIKit)
        lock.lock()
        defer { lock.unlock() }
        guard !installed else { return }
        installed = true

        let center = NotificationCenter.default
        _ = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in
            onForeground()
        }
        _ = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
            onBackground()
        }
        #else
        _ = onForeground
        _ = onBackground
        #endif
    }
}
