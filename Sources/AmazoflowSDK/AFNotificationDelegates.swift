import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

/// Notification support shared by the leaf and chaining delegates (port of the notification half of
/// `AmazoflowFlutterPlugin`). Foundation only: the pure recording path runs on Linux, and the
/// `UNNotificationResponse` entry points are behind `canImport(UserNotifications)`.
enum AFNotificationSupport {
    /// Category applied by the server (`apns.payload.aps.category`). Dismissals are only reported for
    /// categories that set `.customDismissAction`.
    static let defaultCategoryIdentifier = "af_default"

    /// The one native pending store, shared with the core's `AFNativePendingEventSource`. One instance
    /// matters: two instances would hold two locks over the same UserDefaults key.
    static let pendingStore = AFPendingStore()

    private static let lock = NSLock()
    private static var installed = false
    /// Strong reference. UNUserNotificationCenter holds its delegate weakly.
    private static var strongDelegate: AnyObject?

    /// Records the event for an AmazoFlow push. Returns false, and records nothing, for other pushes.
    ///
    /// - Parameters:
    ///   - userInfo: The push's userInfo; the `af` key holds the payload.
    ///   - actionIdentifier: The response's action identifier (default, dismiss, or an action button).
    ///   - date: When the response was received.
    ///   - store: Where the event is appended. Production uses `pendingStore`.
    @discardableResult
    static func record(userInfo: [AnyHashable: Any], actionIdentifier: String, at date: Date = Date(),
                       store: AFPendingStore = pendingStore) -> Bool {
        guard let payload = AFPayload.from(userInfo: userInfo) else { return false }
        let event = AFPendingEvent.from(actionIdentifier: actionIdentifier, payload: payload, at: date)
        store.append(event)
        return true
    }

    #if canImport(UserNotifications)
    /// Records a notification response. Returns true when it was an AmazoFlow push.
    @discardableResult
    static func record(response: UNNotificationResponse, store: AFPendingStore = pendingStore) -> Bool {
        record(userInfo: response.notification.request.content.userInfo,
               actionIdentifier: response.actionIdentifier,
               store: store)
    }

    /// Installs the delegate once (spec/m2-contract.md section 10). With no delegate, a leaf delegate
    /// that implements only `didReceive` is installed. With one (for example Firebase Messaging), a
    /// chaining delegate forwards `willPresent` and `didReceive` to it. Never re-asserted afterwards.
    static func install() {
        lock.lock()
        defer { lock.unlock() }
        guard !installed else { return }
        installed = true

        let center = UNUserNotificationCenter.current()
        let delegate: UNUserNotificationCenterDelegate
        if let existing = center.delegate {
            delegate = AFChainingNotificationDelegate(previous: existing)
        } else {
            delegate = AFLeafNotificationDelegate()
        }
        strongDelegate = delegate
        center.delegate = delegate
        registerDefaultCategory(center)
    }

    /// Adds `af_default` to the host's categories, keeping every existing category.
    private static func registerDefaultCategory(_ center: UNUserNotificationCenter) {
        center.getNotificationCategories { existing in
            guard !existing.contains(where: { $0.identifier == defaultCategoryIdentifier }) else { return }
            let category = UNNotificationCategory(
                identifier: defaultCategoryIdentifier,
                actions: [],
                intentIdentifiers: [],
                options: [.customDismissAction])
            center.setNotificationCategories(existing.union([category]))
        }
    }
    #endif
}

#if canImport(UserNotifications)
/// Installed when the app has no notification delegate. Implements only `didReceive`.
final class AFLeafNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        AFNotificationSupport.handleResponse(response)
        completionHandler()
    }
}

/// Installed when another delegate already exists. Records AmazoFlow responses, then forwards both
/// `willPresent` and `didReceive` to that delegate, which calls the one completion handler. If the
/// previous delegate does not implement a method, the default is used: no presentation in the
/// foreground, and an empty completion for `didReceive`.
final class AFChainingNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    private let previous: UNUserNotificationCenterDelegate

    init(previous: UNUserNotificationCenterDelegate) {
        self.previous = previous
        super.init()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let selector = #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:willPresent:withCompletionHandler:))
        if previous.responds(to: selector) {
            previous.userNotificationCenter?(center, willPresent: notification, withCompletionHandler: completionHandler)
        } else {
            completionHandler([])
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        AFNotificationSupport.handleResponse(response)
        let selector = #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:didReceive:withCompletionHandler:))
        if previous.responds(to: selector) {
            previous.userNotificationCenter?(center, didReceive: response, withCompletionHandler: completionHandler)
        } else {
            completionHandler()
        }
    }
}

extension AFNotificationSupport {
    /// Records the response, then asks the live core to drain now so the open is delivered while the
    /// app runs (the foreground drain covers the rest). Called from the delegates.
    static func handleResponse(_ response: UNNotificationResponse) {
        if record(response: response) {
            AFFacade.shared.requestNotificationDrain()
        }
    }
}
#endif
