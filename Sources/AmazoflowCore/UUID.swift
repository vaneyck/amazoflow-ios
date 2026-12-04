import Foundation

/// Errors thrown by the pure logic modules.
public enum AFError: Error, Equatable {
    /// A caller passed a value the operation cannot accept (for example a malformed UUID namespace
    /// or a part containing `|`).
    case invalidArgument(String)
}

/// UUID generation (port of uuid.dart). Output is lower-case, hyphenated, 36 characters.
public enum AFUUID {
    /// Namespace for receipt message ids (contract section 3):
    /// uuidv5(NAMESPACE_URL, `https://amazoflow.com/spec/sdk/receipt`).
    public static let receiptNamespace = "9d742aaf-a838-5112-a725-b1304ef88bc9"

    /// Generates an RFC 4122 version 4 (random) UUID using `SystemRandomNumberGenerator`.
    public static func v4() -> String {
        var rng = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in bytes.indices {
            bytes[i] = UInt8.random(in: 0...255, using: &rng)
        }
        bytes[6] = (bytes[6] & 0x0f) | 0x40
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return format(bytes)
    }

    /// Generates an RFC 4122 version 5 (SHA-1, name-based) UUID.
    ///
    /// - Parameters:
    ///   - namespace: a UUID string (hyphens optional).
    ///   - name: hashed as UTF-8.
    /// - Throws: `AFError.invalidArgument` when `namespace` is not a UUID.
    public static func v5(namespace: String, name: String) throws -> String {
        let namespaceBytes = try parseUUID(namespace)
        let digest = sha1(namespaceBytes + Array(name.utf8))
        var bytes = Array(digest[0..<16])
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return format(bytes)
    }

    /// The stable `messageId` of a receipt (contract section 3): uuidv5 of
    /// `nid|installationId|type|actionId`, with an empty `actionId` when absent.
    ///
    /// - Throws: `AFError.invalidArgument` when any part contains `|`.
    public static func receiptMessageId(nid: String, installationId: String, type: String,
                                        actionId: String? = nil) throws -> String {
        let action = actionId ?? ""
        for part in [nid, installationId, type, action] where part.contains("|") {
            throw AFError.invalidArgument("part must not contain \"|\"")
        }
        return try v5(namespace: receiptNamespace,
                      name: "\(nid)|\(installationId)|\(type)|\(action)")
    }

    // MARK: - Formatting and parsing

    private static let hexDigits = Array("0123456789abcdef".utf8)

    private static func format(_ b: [UInt8]) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(36)
        for (index, byte) in b.enumerated() {
            if index == 4 || index == 6 || index == 8 || index == 10 {
                out.append(UInt8(ascii: "-"))
            }
            out.append(hexDigits[Int(byte >> 4)])
            out.append(hexDigits[Int(byte & 0x0f)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Accepts a UUID with optional hyphens anywhere (as the Dart port does) and returns its 16 bytes.
    private static func parseUUID(_ uuid: String) throws -> [UInt8] {
        let hex = Array(uuid.utf8).filter { $0 != UInt8(ascii: "-") }
        guard hex.count == 32 else {
            throw AFError.invalidArgument("namespace is not a UUID")
        }
        var out: [UInt8] = []
        out.reserveCapacity(16)
        var i = 0
        while i < 32 {
            guard let hi = nibble(hex[i]), let lo = nibble(hex[i + 1]) else {
                throw AFError.invalidArgument("namespace is not a UUID")
            }
            out.append(hi << 4 | lo)
            i += 2
        }
        return out
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return c - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return c - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return c - UInt8(ascii: "A") + 10
        default: return nil
        }
    }

    // MARK: - SHA-1 (FIPS 180-4), hand-written so the module needs no crypto framework

    private static func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x << n) | (x >> (32 - n))
    }

    static func sha1(_ input: [UInt8]) -> [UInt8] {
        var h: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]

        var data = input
        let bitLength = UInt64(input.count) &* 8
        data.append(0x80)
        while data.count % 64 != 56 {
            data.append(0)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(shift)))
        }

        var w = [UInt32](repeating: 0, count: 80)
        var chunk = 0
        while chunk < data.count {
            for i in 0..<16 {
                let o = chunk + i * 4
                w[i] = UInt32(data[o]) << 24
                    | UInt32(data[o + 1]) << 16
                    | UInt32(data[o + 2]) << 8
                    | UInt32(data[o + 3])
            }
            for i in 16..<80 {
                w[i] = rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1)
            }

            var a = h[0]
            var b = h[1]
            var c = h[2]
            var d = h[3]
            var e = h[4]
            for i in 0..<80 {
                let f: UInt32
                let k: UInt32
                switch i {
                case 0..<20:
                    f = (b & c) | (~b & d)
                    k = 0x5A827999
                case 20..<40:
                    f = b ^ c ^ d
                    k = 0x6ED9EBA1
                case 40..<60:
                    f = (b & c) | (b & d) | (c & d)
                    k = 0x8F1BBCDC
                default:
                    f = b ^ c ^ d
                    k = 0xCA62C1D6
                }
                let temp = rotl(a, 5) &+ f &+ e &+ k &+ w[i]
                e = d
                d = c
                c = rotl(b, 30)
                b = a
                a = temp
            }
            h[0] = h[0] &+ a
            h[1] = h[1] &+ b
            h[2] = h[2] &+ c
            h[3] = h[3] &+ d
            h[4] = h[4] &+ e
            chunk += 64
        }

        var out: [UInt8] = []
        out.reserveCapacity(20)
        for word in h {
            out.append(UInt8(truncatingIfNeeded: word >> 24))
            out.append(UInt8(truncatingIfNeeded: word >> 16))
            out.append(UInt8(truncatingIfNeeded: word >> 8))
            out.append(UInt8(truncatingIfNeeded: word))
        }
        return out
    }
}
