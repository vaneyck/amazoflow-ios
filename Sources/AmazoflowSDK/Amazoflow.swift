import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

/// The AmazoFlow SDK facade (frozen public API, docs/plans/native-port.md).
///
/// Every call is safe before `initialize`: it is queued with its call-time timestamp and replayed
/// in order once the core has started. Calls are never ordered out of sequence, and nothing throws.
/// Calls return at once; the work happens on the SDK's serial path.
public enum Amazoflow {
    /// Starts the SDK. Fire and forget: returns at once.
    ///
    /// - Parameters:
    ///   - publishableKey: The publishable key from the AmazoFlow dashboard.
    ///   - options: SDK options. `enabled == false` turns the SDK off.
    public static func initialize(publishableKey: String, options: AmazoflowOptions = AmazoflowOptions()) {
        AFFacade.shared.initialize(publishableKey: publishableKey, options: options)
    }

    /// Starts the SDK and returns when the start has finished.
    public static func initialize(publishableKey: String, options: AmazoflowOptions) async {
        await AFFacade.shared.initializeAndWait(publishableKey: publishableKey, options: options)
    }

    /// Identifies the user. Repeating the current user does nothing.
    public static func identify(_ userId: String, traits: [String: Any]? = nil) {
        AFFacade.shared.enqueue { runtime in
            await runtime.identify(userId, traits: traits)
        }
    }

    /// Clears the identified user.
    public static func reset() {
        AFFacade.shared.enqueue { runtime in
            await runtime.reset()
        }
    }

    /// Records an event.
    public static func track(_ name: String, properties: [String: Any]? = nil) {
        AFFacade.shared.enqueue { runtime in
            await runtime.track(name, properties: properties)
        }
    }

    /// Sets user properties.
    public static func setUserProperties(_ properties: [String: Any]) {
        AFFacade.shared.enqueue { runtime in
            await runtime.setUserProperties(properties)
        }
    }

    /// Sets the push token (the FCM token), or clears it with nil.
    public static func setPushToken(_ token: String?) {
        AFFacade.shared.enqueue { runtime in
            await runtime.setPushToken(token)
        }
    }

    /// Records a screen view by hand. Does nothing when `autocaptureScreens` is off.
    public static func screenView(_ route: String) {
        AFFacade.shared.enqueue { runtime in
            await runtime.screenView(route)
        }
    }

    /// Sends the queued events now. Returns when the flush has finished.
    public static func flush() async {
        await AFFacade.shared.flushAndWait()
    }

    /// The installation id. Nil until `initialize` has completed (or when the SDK is disabled).
    public static var installationId: String? {
        AFFacade.shared.installationId
    }

    /// Notification opens: `onOpened`, `openedStream` and `getInitialOpen`. Works with no UI.
    public static var notifications: AmazoflowNotifications {
        AFFacade.shared.notifications
    }

    #if canImport(UserNotifications)
    /// Installs the notification delegate and the `af_default` category. Idempotent. Call it in
    /// `application(_:didFinishLaunchingWithOptions:)`. Keeps any delegate already set on the notification
    /// center and forwards `willPresent` and `didReceive` to it.
    public static func installNotificationSupport() {
        AFNotificationSupport.install()
    }

    /// For hosts that own the notification delegate: records an AmazoFlow notification response.
    /// Returns true when the response was an AmazoFlow push (it is recorded then), false otherwise.
    /// Call it from `userNotificationCenter(_:didReceive:withCompletionHandler:)`.
    public static func handleNotificationResponse(_ response: UNNotificationResponse) -> Bool {
        let recorded = AFNotificationSupport.record(response: response)
        if recorded {
            AFFacade.shared.requestNotificationDrain()
        }
        return recorded
    }
    #endif
}
