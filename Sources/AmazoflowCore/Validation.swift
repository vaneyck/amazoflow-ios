import Foundation

/// Input validation (port of validation.dart). Each check returns `nil` when the input is valid,
/// or the reason it must be dropped (the same wording as the Dart SDK).
public enum AFValidation {
    /// Maximum length of an event name, in UTF-16 code units (as Dart counts `String.length`).
    public static let maxEventNameLength = 64
    /// Maximum number of keys in event or user properties.
    public static let maxPropertyCount = 50
    /// Maximum length of a user id, in UTF-16 code units.
    public static let maxUserIdLength = 256

    private static let maxJSONDepth = 8
    private static let traitKeys = ["email", "name", "photoUrl"]

    /// Event names: 1 to 64 characters.
    public static func eventName(_ name: String) -> String? {
        if name.isEmpty { return "event name is empty" }
        if name.utf16.count > maxEventNameLength {
            return "event name longer than \(maxEventNameLength) characters"
        }
        return nil
    }

    /// Event properties: at most 50 keys, JSON-compatible values nested at most 8 levels deep.
    /// `nil` properties are valid.
    public static func properties(_ properties: [String: Any]?) -> String? {
        guard let properties = properties else { return nil }
        if properties.count > maxPropertyCount {
            return "more than \(maxPropertyCount) properties"
        }
        for (key, value) in properties.sorted(by: { $0.key < $1.key }) {
            if !isJSONCompatible(value, depth: 0) {
                return "property \"\(key)\" is not JSON-compatible"
            }
        }
        return nil
    }

    /// User properties: 1 to 50 keys, each value a JSON scalar (null, bool, string or finite number).
    public static func userProperties(_ properties: [String: Any]) -> String? {
        if properties.isEmpty { return "no properties" }
        if properties.count > maxPropertyCount {
            return "more than \(maxPropertyCount) properties"
        }
        for (key, value) in properties.sorted(by: { $0.key < $1.key }) {
            if !isJSONScalar(value) {
                return "user property \"\(key)\" is not a JSON scalar"
            }
        }
        return nil
    }

    /// User ids: 1 to 256 characters, no `/`.
    public static func userId(_ userId: String) -> String? {
        if userId.isEmpty { return "userId is empty" }
        if userId.utf16.count > maxUserIdLength {
            return "userId longer than \(maxUserIdLength) characters"
        }
        if userId.contains("/") { return "userId contains \"/\"" }
        return nil
    }

    /// Keeps only the traits the backend understands (`email`, `name`, `photoUrl`), and only
    /// non-empty strings. Returns `nil` when nothing is left or the input is `nil`.
    public static func filterTraits(_ traits: [String: Any]?) -> [String: Any]? {
        guard let traits = traits else { return nil }
        var out: [String: Any] = [:]
        for key in traitKeys {
            if let value = traits[key] as? String, !value.isEmpty {
                out[key] = value
            }
        }
        return out.isEmpty ? nil : out
    }

    // MARK: - JSON classification

    private enum Kind {
        case bool
        case number(finite: Bool)
        case string
        case array([Any])
        case object([String: Any])
        case other
    }

    /// Unwraps Optional boxes. Returns `nil` for JSON null (NSNull or an empty Optional).
    private static func unwrapNull(_ value: Any) -> Any? {
        if value is NSNull { return nil }
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            return mirror.children.first?.value
        }
        return value
    }

    private static func classify(_ value: Any) -> Kind {
        if value is String { return .string }
        // On Linux, Bool and Int are also NSNumber, and NSNumber(value: 1) is also `is Bool`.
        // Foundation encodes Bool with the objC type "c", so use that to tell them apart.
        if let number = value as? NSNumber {
            if String(cString: number.objCType) == "c" { return .bool }
            return .number(finite: number.doubleValue.isFinite)
        }
        if value is Bool { return .bool }
        if let array = value as? [Any] { return .array(array) }
        if let object = value as? [String: Any] { return .object(object) }
        return .other
    }

    private static func isJSONScalar(_ raw: Any) -> Bool {
        guard let value = unwrapNull(raw) else { return true }
        switch classify(value) {
        case .bool, .string: return true
        case .number(let finite): return finite
        case .array, .object, .other: return false
        }
    }

    private static func isJSONCompatible(_ raw: Any, depth: Int) -> Bool {
        if depth > maxJSONDepth { return false }
        guard let value = unwrapNull(raw) else { return true }
        switch classify(value) {
        case .bool, .string: return true
        case .number(let finite): return finite
        case .array(let items):
            return items.allSatisfy { isJSONCompatible($0, depth: depth + 1) }
        case .object(let object):
            return object.values.allSatisfy { isJSONCompatible($0, depth: depth + 1) }
        case .other: return false
        }
    }
}
