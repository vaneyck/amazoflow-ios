import Foundation

/// The `af` key of an AmazoFlow push (spec/m2-contract.md section 2).
///
/// Foundation only, so it can be unit-tested with `swift test` without Flutter.
public struct AFPayload: Equatable {
    /// Key under which FCM places the JSON string in the push's userInfo.
    public static let key = "af"
    /// Payload version this parser understands. Other versions are ignored.
    public static let supportedVersion = 1

    /// Notification id: `n_` followed by 20 lowercase base32 characters.
    public let nid: String
    /// Deep link (`dl`), or nil when the server dropped it. Not checked here; routing decides.
    public let deepLink: String?
    /// The opaque `m` object as JSON text. The SDK echoes it in receipts and never reads it.
    public let metadataJSON: String?

    public init(nid: String, deepLink: String?, metadataJSON: String?) {
        self.nid = nid
        self.deepLink = deepLink
        self.metadataJSON = metadataJSON
    }

    /// Reads the payload from a notification's userInfo. Returns nil for pushes that are not AmazoFlow pushes.
    public static func from(userInfo: [AnyHashable: Any]) -> AFPayload? {
        guard let raw = userInfo[key] as? String else { return nil }
        return parse(json: raw)
    }

    /// Parses the JSON text of the `af` value. Returns nil when the version or the nid is not usable.
    public static func parse(json: String) -> AFPayload? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: []),
              let fields = object as? [String: Any] else {
            return nil
        }
        guard let version = fields["v"] as? Int, version == supportedVersion else { return nil }
        guard let nid = fields["nid"] as? String, isValidNid(nid) else { return nil }

        var deepLink: String? = nil
        if let value = fields["dl"] as? String, !value.isEmpty {
            deepLink = value
        }

        var metadataJSON: String? = nil
        if let metadata = fields["m"] as? [String: Any],
           let encoded = try? JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys]) {
            metadataJSON = String(data: encoded, encoding: .utf8)
        }

        return AFPayload(nid: nid, deepLink: deepLink, metadataJSON: metadataJSON)
    }

    /// `n_` plus exactly 20 characters from the lowercase RFC 4648 base32 alphabet (contract section 1).
    public static func isValidNid(_ nid: String) -> Bool {
        let prefix = "n_"
        let alphabet = Set("abcdefghijklmnopqrstuvwxyz234567")
        guard nid.hasPrefix(prefix) else { return false }
        let body = nid.dropFirst(prefix.count)
        return body.count == 20 && body.allSatisfy { alphabet.contains($0) }
    }
}
