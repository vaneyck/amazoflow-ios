import Foundation

/// A notification the user opened, or tapped an action button on.
///
/// Port of Dart `NotificationOpen` (`lib/src/notifications.dart`).
///
/// Equality: `nid`, `type`, `at`, `actionId` and `deepLink` are compared as values. `metadata`
/// is compared by its JSON text with sorted keys, so two dictionaries with the same content are
/// equal whatever their internal order. Metadata produced by `AFPendingEventParser` always comes
/// from JSON, so it always serialises.
public struct AFNotificationOpen: Equatable {
    /// Notification id (`n_...`), as sent in the push payload.
    public var nid: String
    /// `opened` (the notification body) or `action_tapped` (an action button).
    public var type: String
    /// When the response was received, in UTC.
    public var at: Date
    /// The action identifier for `action_tapped`; nil otherwise.
    public var actionId: String?
    /// The link from the push, as received. Not checked here: routing is a separate step.
    /// Nil when the server dropped it.
    public var deepLink: String?
    /// The opaque `m` object from the push, or nil.
    public var metadata: [String: Any]?

    public init(nid: String, type: String, at: Date, actionId: String? = nil,
                deepLink: String? = nil, metadata: [String: Any]? = nil) {
        self.nid = nid
        self.type = type
        self.at = at
        self.actionId = actionId
        self.deepLink = deepLink
        self.metadata = metadata
    }

    public static func == (lhs: AFNotificationOpen, rhs: AFNotificationOpen) -> Bool {
        lhs.nid == rhs.nid
            && lhs.type == rhs.type
            && lhs.at == rhs.at
            && lhs.actionId == rhs.actionId
            && lhs.deepLink == rhs.deepLink
            && afMetadataText(lhs.metadata) == afMetadataText(rhs.metadata)
    }
}

/// A native pending event after normalization. `type` is `opened`, `action_tapped` or `dismissed`.
///
/// Port of Dart `PendingNotificationEvent`.
public struct AFParsedPendingEvent {
    public var nid: String
    public var type: String
    public var at: Date
    public var actionId: String?
    public var deepLink: String?
    public var metadata: [String: Any]?

    public init(nid: String, type: String, at: Date, actionId: String? = nil,
                deepLink: String? = nil, metadata: [String: Any]? = nil) {
        self.nid = nid
        self.type = type
        self.at = at
        self.actionId = actionId
        self.deepLink = deepLink
        self.metadata = metadata
    }

    /// True for events the host sees as opens (`opened` and `action_tapped`).
    /// A dismissal only produces a receipt.
    public var isOpen: Bool {
        type == AFEventType.opened.rawValue || type == AFEventType.actionTapped.rawValue
    }

    /// The host-facing open for this event. Check `isOpen` first: for a dismissal this returns
    /// an `AFNotificationOpen` whose `type` is `dismissed`, which hosts are not meant to see.
    public func toOpen() -> AFNotificationOpen {
        AFNotificationOpen(nid: nid, type: type, at: at, actionId: actionId,
                           deepLink: deepLink, metadata: metadata)
    }
}

/// Normalizes one event from `drainPendingEvents`.
///
/// Port of Dart `parsePendingEvent`. The two platforms store different shapes: Android has an
/// ISO `ts` and no `type` (always an open); iOS has `type`, `at` in epoch milliseconds,
/// `actionId`, and `m` as JSON text. Returns nil when the event cannot be used.
public enum AFPendingEventParser {
    /// Normalizes `raw`. `fallbackAt` is used when the event carries no usable time.
    public static func parse(_ raw: AFJSON, fallbackAt: Date) -> AFParsedPendingEvent? {
        guard let nid = raw["nid"] as? String, AFPayload.isValidNid(nid) else { return nil }

        // A missing or null type means an open (Android has no type field).
        let type: String
        if let value = afValue(raw, "type") {
            guard let text = value as? String else { return nil }
            type = text
        } else {
            type = AFEventType.opened.rawValue
        }
        guard AFEventType(rawValue: type) != nil else { return nil }

        var actionId: String? = nil
        if type == AFEventType.actionTapped.rawValue {
            guard let value = afValue(raw, "actionId") as? String,
                  !value.isEmpty, !value.contains("|") else { return nil }
            actionId = value
        }

        let at = afTimeOf(raw) ?? fallbackAt

        var deepLink: String? = nil
        if let value = afValue(raw, "dl") as? String, !value.isEmpty {
            deepLink = value
        }

        return AFParsedPendingEvent(nid: nid, type: type, at: at, actionId: actionId,
                                    deepLink: deepLink, metadata: afMetadataOf(afValue(raw, "m")))
    }
}

// MARK: - Helpers

/// The value under `key`, or nil when it is absent or JSON null (Dart `raw[key] ?? default`).
private func afValue(_ raw: AFJSON, _ key: String) -> Any? {
    guard let value = raw[key], !(value is NSNull) else { return nil }
    return value
}

/// Time from ISO `ts` (preferred) or epoch-millisecond `at`; nil when neither is usable.
private func afTimeOf(_ raw: AFJSON) -> Date? {
    if let ts = afValue(raw, "ts") as? String, let parsed = AFISO8601.parseLenient(ts) {
        return parsed
    }
    guard let ms = afEpochMilliseconds(afValue(raw, "at")) else { return nil }
    // Dart uses `at.toInt()`: whole milliseconds, truncated toward zero.
    return Date(timeIntervalSince1970: ms.rounded(.towardZero) / 1000)
}

/// Epoch milliseconds from a JSON number (Dart `num`). Booleans are not numbers (JSON booleans
/// are `Bool` on both Darwin and Linux). Returns nil for non-numbers and non-finite values.
private func afEpochMilliseconds(_ value: Any?) -> Double? {
    guard let value = value, !(value is Bool) else { return nil }
    let ms: Double
    switch value {
    case let v as Int: ms = Double(v)
    case let v as Int64: ms = Double(v)
    case let v as Double: ms = v
    case let v as Float: ms = Double(v)
    case let v as NSNumber: ms = v.doubleValue
    default: return nil
    }
    return ms.isFinite ? ms : nil
}

/// `m` as an object: a dictionary as is, or JSON text of an object. Nil otherwise.
private func afMetadataOf(_ value: Any?) -> [String: Any]? {
    if let dictionary = value as? [String: Any] {
        return dictionary
    }
    if let text = value as? String,
       let data = text.data(using: .utf8),
       let decoded = try? JSONSerialization.jsonObject(with: data, options: []),
       let dictionary = decoded as? [String: Any] {
        return dictionary
    }
    return nil
}

/// Sorted-key JSON text of a metadata object, or nil when there is none.
private func afMetadataText(_ metadata: [String: Any]?) -> String? {
    guard let metadata = metadata else { return nil }
    guard let data = try? JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys]) else {
        return nil
    }
    return String(data: data, encoding: .utf8)
}


private func afDaysIn(month: Int, year: Int) -> Int {
    switch month {
    case 2:
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        return leap ? 29 : 28
    case 4, 6, 9, 11: return 30
    default: return 31
    }
}

/// Days since 1970-01-01 for a proleptic Gregorian date (H. Hinnant's algorithm).
private func afDaysFromCivil(year: Int, month: Int, day: Int) -> Int {
    let y = month <= 2 ? year - 1 : year
    let era = (y >= 0 ? y : y - 399) / 400
    let yearOfEra = y - era * 400
    let monthIndex = month > 2 ? month - 3 : month + 9
    let dayOfYear = (153 * monthIndex + 2) / 5 + day - 1
    let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
    return era * 146097 + dayOfEra - 719468
}
