import Foundation

/// Where `AmazoflowNotifications` gets opens from. `AFRuntime` conforms; tests use a fake.
protocol AFOpenSource: Sendable {
    func addOpenedHandler(_ handler: @escaping @Sendable (AFNotificationOpen) -> Void) -> AFSubscription
    func openedStream() -> AsyncStream<AFNotificationOpen>
    func getInitialOpen() async -> AFNotificationOpen?
}

extension AFRuntime: AFOpenSource {}

/// Notification opens, for hosts that route deep links themselves (`Amazoflow.notifications`).
///
/// Works with no UI: nothing here touches UIKit or a view controller.
public final class AmazoflowNotifications {
    private let source: AFOpenSource

    init(source: AFOpenSource) {
        self.source = source
    }

    /// Calls `handler` on the main queue for every notification the user opened, or whose action
    /// button they tapped, from any time, until the returned subscription is cancelled. The core
    /// emits on its own thread, so this hops to main before calling the handler.
    public func onOpened(_ handler: @escaping (AFNotificationOpen) -> Void) -> AFSubscription {
        source.addOpenedHandler { open in
            DispatchQueue.main.async {
                handler(open)
            }
        }
    }

    /// A stream of opens from now on. Each access makes a new stream. Elements arrive on the thread
    /// that emitted them, not on main. The stream ends when the SDK is shut down.
    public var openedStream: AsyncStream<AFNotificationOpen> {
        source.openedStream()
    }

    /// The open that launched the app, returned once. Waits until the launch is complete (an
    /// initialize, or the start drain, has finished). Later calls return nil. Nil when the app was
    /// not launched from a notification, or when the SDK is disabled.
    public func getInitialOpen() async -> AFNotificationOpen? {
        await source.getInitialOpen()
    }
}
