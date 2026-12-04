import Foundation

/// Event types recorded from notification responses. Raw values match receipt `type` names (contract section 3).
public enum AFEventType: String, Equatable {
    case opened
    case actionTapped = "action_tapped"
    case dismissed
}

/// One user interaction with an AmazoFlow notification, waiting for Dart to drain it.
public struct AFPendingEvent: Equatable {
    public let type: AFEventType
    public let nid: String
    /// Action identifier for `action_tapped`; nil otherwise.
    public let actionId: String?
    public let deepLink: String?
    public let metadataJSON: String?
    /// Milliseconds since the Unix epoch, when the response was received.
    public let timestampMs: Double

    public init(type: AFEventType, nid: String, actionId: String?, deepLink: String?,
                metadataJSON: String?, timestampMs: Double) {
        self.type = type
        self.nid = nid
        self.actionId = actionId
        self.deepLink = deepLink
        self.metadataJSON = metadataJSON
        self.timestampMs = timestampMs
    }

    /// Maps a notification response to an event. The two identifiers are the values of
    /// `UNNotificationDefaultActionIdentifier` and `UNNotificationDismissActionIdentifier`;
    /// any other identifier is an action button.
    public static func from(actionIdentifier: String, payload: AFPayload, at date: Date) -> AFPendingEvent {
        let type: AFEventType
        var actionId: String? = nil
        switch actionIdentifier {
        case defaultActionIdentifier:
            type = .opened
        case dismissActionIdentifier:
            type = .dismissed
        default:
            type = .actionTapped
            actionId = actionIdentifier
        }
        return AFPendingEvent(type: type, nid: payload.nid, actionId: actionId,
                              deepLink: payload.deepLink, metadataJSON: payload.metadataJSON,
                              timestampMs: date.timeIntervalSince1970 * 1000)
    }

    public static let defaultActionIdentifier = "com.apple.UNNotificationDefaultActionIdentifier"
    public static let dismissActionIdentifier = "com.apple.UNNotificationDismissActionIdentifier"

    /// Property-list safe form: only String and Double values, and absent keys instead of nil.
    public var dictionary: [String: Any] {
        var result: [String: Any] = [
            "type": type.rawValue,
            "nid": nid,
            "at": timestampMs,
        ]
        if let actionId = actionId { result["actionId"] = actionId }
        if let deepLink = deepLink { result["dl"] = deepLink }
        if let metadataJSON = metadataJSON { result["m"] = metadataJSON }
        return result
    }

    public init?(dictionary: [String: Any]) {
        guard let rawType = dictionary["type"] as? String,
              let type = AFEventType(rawValue: rawType),
              let nid = dictionary["nid"] as? String,
              let timestampMs = dictionary["at"] as? Double else {
            return nil
        }
        self.init(type: type, nid: nid,
                  actionId: dictionary["actionId"] as? String,
                  deepLink: dictionary["dl"] as? String,
                  metadataJSON: dictionary["m"] as? String,
                  timestampMs: timestampMs)
    }
}

/// Native pending-events store in UserDefaults under `af_pending_events`.
///
/// Written from notification callbacks, which can run with no Dart engine. Dart drains it on
/// initialize and on resume (P2A-3b). The list is capped so it cannot grow without bound.
public final class AFPendingStore: @unchecked Sendable {
    // @unchecked: every access to `defaults` and `key` happens under `lock`, so the store is safe to
    // share across threads. Needed because AFPendingEventSource (a frozen seam) requires Sendable.
    public static let defaultKey = "af_pending_events"
    public static let maxEvents = 100

    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, key: String = AFPendingStore.defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    /// Appends an event, dropping the oldest ones beyond `maxEvents`.
    public func append(_ event: AFPendingEvent) {
        lock.lock()
        defer { lock.unlock() }
        var stored = defaults.array(forKey: key) ?? []
        stored.append(event.dictionary)
        if stored.count > AFPendingStore.maxEvents {
            stored.removeFirst(stored.count - AFPendingStore.maxEvents)
        }
        defaults.set(stored, forKey: key)
    }

    /// Returns all pending events, oldest first, and removes them from the store.
    /// Entries that do not parse are dropped.
    public func drain() -> [AFPendingEvent] {
        lock.lock()
        defer { lock.unlock() }
        let stored = defaults.array(forKey: key) ?? []
        defaults.removeObject(forKey: key)
        return stored.compactMap { entry in
            (entry as? [String: Any]).flatMap { AFPendingEvent(dictionary: $0) }
        }
    }
}
