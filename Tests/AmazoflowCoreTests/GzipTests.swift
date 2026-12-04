import Foundation
import XCTest
@testable import AmazoflowCore

// Gzip tests for the batch body (port of the gzip round trip in test/sync_client_test.dart), plus a
// small hand-written inflate so the output is checked byte for byte on every platform: stored
// blocks on Linux, `COMPRESSION_ZLIB` output on Apple (fixed and dynamic Huffman blocks).

/// Error raised by the test inflate.
struct AFTestInflateError: Error {
    let message: String
}

/// LSB-first bit reader over a byte array (RFC 1951 section 3.1.1).
struct AFTestBitReader {
    let bytes: [UInt8]
    /// Index of the next byte not yet loaded into the bit buffer.
    var position: Int
    private var buffer: UInt32 = 0
    private var bufferedBits = 0

    init(bytes: [UInt8], position: Int) {
        self.bytes = bytes
        self.position = position
    }

    /// Reads `n` bits (0...24), least significant bit first.
    mutating func bits(_ n: Int) throws -> Int {
        while bufferedBits < n {
            guard position < bytes.count else {
                throw AFTestInflateError(message: "unexpected end of data")
            }
            buffer |= UInt32(bytes[position]) << UInt32(bufferedBits)
            position += 1
            bufferedBits += 8
        }
        let mask = (UInt32(1) << UInt32(n)) &- 1
        let value = Int(buffer & mask)
        buffer >>= UInt32(n)
        bufferedBits -= n
        return value
    }

    /// Drops the bits left in the current byte, so the next read starts on a byte boundary.
    mutating func alignToByte() {
        buffer = 0
        bufferedBits = 0
    }
}

/// Canonical Huffman decoder (the `construct` and `decode` of zlib's puff.c).
struct AFTestHuffman {
    private var counts = [Int](repeating: 0, count: 16)
    private var symbols: [Int]

    init(lengths: [Int]) {
        for length in lengths {
            counts[length] += 1
        }
        counts[0] = 0
        var offsets = [Int](repeating: 0, count: 16)
        for length in 1..<15 {
            offsets[length + 1] = offsets[length] + counts[length]
        }
        symbols = [Int](repeating: 0, count: lengths.count)
        for (symbol, length) in lengths.enumerated() where length != 0 {
            symbols[offsets[length]] = symbol
            offsets[length] += 1
        }
    }

    func decode(_ reader: inout AFTestBitReader) throws -> Int {
        var code = 0
        var first = 0
        var index = 0
        for length in 1...15 {
            code |= try reader.bits(1)
            let count = counts[length]
            if code - count < first {
                return symbols[index + (code - first)]
            }
            index += count
            first += count
            first <<= 1
            code <<= 1
        }
        throw AFTestInflateError(message: "invalid Huffman code")
    }
}

private let afTestLengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
                                35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
private let afTestLengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
                                 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
private let afTestDistanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
                                  257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
                                  8193, 12289, 16385, 24577]
private let afTestDistanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
                                   7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

/// Raw DEFLATE (RFC 1951) decoder for stored, fixed and dynamic blocks. Advances `reader` past the
/// last block and returns the output.
func afTestInflate(_ reader: inout AFTestBitReader) throws -> [UInt8] {
    var out: [UInt8] = []
    var isFinal = 0
    repeat {
        isFinal = try reader.bits(1)
        let type = try reader.bits(2)
        switch type {
        case 0:
            reader.alignToByte()
            let pos = reader.position
            guard pos + 4 <= reader.bytes.count else {
                throw AFTestInflateError(message: "truncated stored block")
            }
            let length = Int(reader.bytes[pos]) | (Int(reader.bytes[pos + 1]) << 8)
            let complement = Int(reader.bytes[pos + 2]) | (Int(reader.bytes[pos + 3]) << 8)
            guard length ^ 0xffff == complement else {
                throw AFTestInflateError(message: "stored LEN/NLEN mismatch")
            }
            guard pos + 4 + length <= reader.bytes.count else {
                throw AFTestInflateError(message: "truncated stored data")
            }
            out.append(contentsOf: reader.bytes[(pos + 4)..<(pos + 4 + length)])
            reader.position = pos + 4 + length
        case 1:
            var lengths = [Int](repeating: 8, count: 288)
            for symbol in 144..<256 { lengths[symbol] = 9 }
            for symbol in 256..<280 { lengths[symbol] = 7 }
            let literal = AFTestHuffman(lengths: lengths)
            let distance = AFTestHuffman(lengths: [Int](repeating: 5, count: 30))
            try afTestCodes(&reader, &out, literal: literal, distance: distance)
        case 2:
            let (literal, distance) = try afTestDynamicTables(&reader)
            try afTestCodes(&reader, &out, literal: literal, distance: distance)
        default:
            throw AFTestInflateError(message: "invalid block type")
        }
    } while isFinal == 0
    return out
}

private func afTestDynamicTables(_ reader: inout AFTestBitReader) throws
    -> (AFTestHuffman, AFTestHuffman) {
    let literalCount = try reader.bits(5) + 257
    let distanceCount = try reader.bits(5) + 1
    let codeLengthCount = try reader.bits(4) + 4
    let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
    var codeLengths = [Int](repeating: 0, count: 19)
    for index in 0..<codeLengthCount {
        codeLengths[order[index]] = try reader.bits(3)
    }
    let codeLengthCode = AFTestHuffman(lengths: codeLengths)
    var lengths: [Int] = []
    while lengths.count < literalCount + distanceCount {
        let symbol = try codeLengthCode.decode(&reader)
        if symbol < 16 {
            lengths.append(symbol)
            continue
        }
        var repeatLength = 0
        var repeatCount = 0
        if symbol == 16 {
            guard let previous = lengths.last else {
                throw AFTestInflateError(message: "repeat with no previous length")
            }
            repeatLength = previous
            let extra = try reader.bits(2)
            repeatCount = 3 + extra
        } else if symbol == 17 {
            let extra = try reader.bits(3)
            repeatCount = 3 + extra
        } else {
            let extra = try reader.bits(7)
            repeatCount = 11 + extra
        }
        for _ in 0..<repeatCount {
            lengths.append(repeatLength)
        }
    }
    guard lengths.count == literalCount + distanceCount else {
        throw AFTestInflateError(message: "code lengths overflow")
    }
    return (AFTestHuffman(lengths: Array(lengths[0..<literalCount])),
            AFTestHuffman(lengths: Array(lengths[literalCount...])))
}

private func afTestCodes(_ reader: inout AFTestBitReader, _ out: inout [UInt8],
                         literal: AFTestHuffman, distance: AFTestHuffman) throws {
    while true {
        let symbol = try literal.decode(&reader)
        if symbol < 256 {
            out.append(UInt8(symbol))
            continue
        }
        if symbol == 256 { return }
        let lengthIndex = symbol - 257
        guard lengthIndex < 29 else {
            throw AFTestInflateError(message: "invalid length symbol")
        }
        let lengthExtra = try reader.bits(afTestLengthExtra[lengthIndex])
        let length = afTestLengthBase[lengthIndex] + lengthExtra
        let distanceSymbol = try distance.decode(&reader)
        guard distanceSymbol < 30 else {
            throw AFTestInflateError(message: "invalid distance symbol")
        }
        let distanceExtra = try reader.bits(afTestDistanceExtra[distanceSymbol])
        let back = afTestDistanceBase[distanceSymbol] + distanceExtra
        guard back <= out.count else {
            throw AFTestInflateError(message: "distance too far back")
        }
        for _ in 0..<length {
            out.append(out[out.count - back])
        }
    }
}

/// Decodes a gzip member: checks the magic and method, skips optional header fields, inflates,
/// then checks the CRC-32 and ISIZE trailer against the output.
func afTestGunzip(_ bytes: [UInt8]) throws -> [UInt8] {
    guard bytes.count >= 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 0x08 else {
        throw AFTestInflateError(message: "not a gzip member")
    }
    let flags = bytes[3]
    var position = 10
    if flags & 0x04 != 0 {
        guard position + 2 <= bytes.count else { throw AFTestInflateError(message: "bad FEXTRA") }
        position += 2 + (Int(bytes[position]) | (Int(bytes[position + 1]) << 8))
    }
    if flags & 0x08 != 0 {
        while position < bytes.count && bytes[position] != 0 { position += 1 }
        position += 1
    }
    if flags & 0x10 != 0 {
        while position < bytes.count && bytes[position] != 0 { position += 1 }
        position += 1
    }
    if flags & 0x02 != 0 { position += 2 }

    var reader = AFTestBitReader(bytes: bytes, position: position)
    let out = try afTestInflate(&reader)
    reader.alignToByte()
    let trailer = reader.position
    guard trailer + 8 == bytes.count else {
        throw AFTestInflateError(message: "wrong trailer length")
    }
    let crc = afTestLittleEndian32(bytes, trailer)
    let size = afTestLittleEndian32(bytes, trailer + 4)
    guard crc == afTestCRC32(out) else { throw AFTestInflateError(message: "CRC-32 mismatch") }
    guard size == UInt32(truncatingIfNeeded: out.count) else {
        throw AFTestInflateError(message: "ISIZE mismatch")
    }
    return out
}

private func afTestLittleEndian32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
    return UInt32(bytes[at]) | (UInt32(bytes[at + 1]) << 8)
        | (UInt32(bytes[at + 2]) << 16) | (UInt32(bytes[at + 3]) << 24)
}

/// Bitwise CRC-32, written separately from the production table so the check is independent.
func afTestCRC32(_ bytes: [UInt8]) -> UInt32 {
    var crc: UInt32 = 0xffff_ffff
    for byte in bytes {
        crc ^= UInt32(byte)
        for _ in 0..<8 {
            crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1
        }
    }
    return crc ^ 0xffff_ffff
}

/// Deterministic pseudo-random text (linear congruential words), for compressible but varied input.
func afTestWords(count: Int) -> [UInt8] {
    let words = ["alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta", "theta", "iota",
                 "kappa", "lambda", "mu", "nu", "xi", "omicron", "pi", "rho", "sigma", "tau",
                 "upsilon", "phi", "chi", "psi", "omega"]
    var state: UInt64 = 12345
    var parts: [String] = []
    for _ in 0..<count {
        state = (state &* 1_103_515_245 &+ 12345) & 0x7fff_ffff
        parts.append(words[Int(state % UInt64(words.count))])
    }
    return Array(parts.joined(separator: " ").utf8)
}

final class GzipTests: XCTestCase {
    func testHeaderIsGzipWithUnknownOS() {
        let encoded = [UInt8](AFGzip.encode(Data("hello".utf8)))
        XCTAssertEqual(Array(encoded.prefix(10)), [0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00,
                                                   0x00, 0xff])
    }

    func testTrailerHoldsCRC32AndISize() {
        for input in [Array("hello world".utf8), afTestWords(count: 300)] {
            let encoded = [UInt8](AFGzip.encode(Data(input)))
            let trailer = Array(encoded.suffix(8))
            let crc = UInt32(trailer[0]) | UInt32(trailer[1]) << 8 | UInt32(trailer[2]) << 16
                | UInt32(trailer[3]) << 24
            let size = UInt32(trailer[4]) | UInt32(trailer[5]) << 8 | UInt32(trailer[6]) << 16
                | UInt32(trailer[7]) << 24
            XCTAssertEqual(crc, afTestCRC32(input))
            XCTAssertEqual(size, UInt32(input.count))
        }
    }

    func testCRC32CheckValue() {
        // The standard check value of CRC-32/ISO-HDLC.
        XCTAssertEqual(AFGzip.crc32(Array("123456789".utf8)), 0xCBF4_3926)
        XCTAssertEqual(AFGzip.crc32([]), 0)
    }

    func testEmptyInputRoundTrips() throws {
        let encoded = [UInt8](AFGzip.encode(Data()))
        XCTAssertEqual(try afTestGunzip(encoded), [])
        XCTAssertEqual(Array(encoded.suffix(8)), [0, 0, 0, 0, 0, 0, 0, 0])
    }

    func testRoundTripsSmallAndLargeInputs() throws {
        let inputs: [[UInt8]] = [
            Array("a".utf8),
            Array(#"{"sentAt":"2026-12-02T18:00:03.120Z","items":[]}"#.utf8),
            afTestWords(count: 400),
            afTestWords(count: 40_000),
            (0..<70_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 3) },
            [UInt8](repeating: 0x41, count: 200_000),
        ]
        for input in inputs {
            let encoded = [UInt8](AFGzip.encode(Data(input)))
            XCTAssertEqual(try afTestGunzip(encoded), input, "input of \(input.count) bytes")
        }
    }

    func testStoredBlocksSplitAtSixtyFiveKilobytes() throws {
        let input = (0..<70_000).map { UInt8(truncatingIfNeeded: $0) }
        let stored = AFGzip.storedBlocks(input)
        // First block: not final, LEN 65535, NLEN 0.
        XCTAssertEqual(Array(stored.prefix(5)), [0x00, 0xff, 0xff, 0x00, 0x00])
        // Second block starts after the 65535 data bytes; it is final, LEN 4465.
        let second = 5 + 65535
        XCTAssertEqual(stored[second], 0x01)
        XCTAssertEqual(Array(stored[(second + 1)..<(second + 5)]),
                       [UInt8(4465 & 0xff), UInt8(4465 >> 8), UInt8((~4465 & 0xffff) & 0xff),
                        UInt8((~4465 & 0xffff) >> 8)])
        var reader = AFTestBitReader(bytes: stored, position: 0)
        XCTAssertEqual(try afTestInflate(&reader), input)
    }

    func testStoredVectorInflates() throws {
        // Raw DEFLATE of "abc" at level 0 (one final stored block), from zlib.
        var reader = AFTestBitReader(bytes: [0x01, 0x03, 0x00, 0xfc, 0xff, 0x61, 0x62, 0x63],
                                     position: 0)
        XCTAssertEqual(try afTestInflate(&reader), Array("abc".utf8))
    }

    func testFixedHuffmanVectorInflates() throws {
        // Raw DEFLATE of "hello" from zlib: one final block with fixed Huffman codes.
        var reader = AFTestBitReader(bytes: [0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00], position: 0)
        XCTAssertEqual(try afTestInflate(&reader), Array("hello".utf8))
    }

    func testDynamicHuffmanVectorInflates() throws {
        // Raw DEFLATE of afTestWords(count: 400) from zlib level 9: one final block with dynamic
        // Huffman codes (BTYPE 2). Checked against the decoder's CRC and length as well.
        let source = afTestWords(count: 400)
        XCTAssertEqual(source.count, 2093)
        XCTAssertEqual(afTestCRC32(source), 0xc3c7_f973)
        let deflated: [UInt8] = [
        0x8d, 0x55, 0x6d, 0xae, 0x83, 0x30, 0x0c, 0xbb, 0x4a, 0xae, 0xd6, 0x6d,
        0x08, 0xaa, 0x47, 0x47, 0x35, 0x40, 0x42, 0x3b, 0xfd, 0x6b, 0x09, 0x34,
        0x1f, 0x4d, 0xab, 0xfd, 0x65, 0xc6, 0xb1, 0x63, 0x87, 0xc5, 0xd5, 0xc3,
        0x12, 0x86, 0xd1, 0xc1, 0x10, 0x57, 0x3f, 0x2f, 0x6f, 0xf8, 0x0e, 0x9b,
        0x83, 0xd1, 0x85, 0xe0, 0x20, 0xec, 0xf0, 0x99, 0x16, 0xf8, 0x73, 0x31,
        0xba, 0x84, 0xf2, 0xcf, 0x4f, 0xfa, 0x1d, 0xd1, 0xef, 0x1d, 0x0e, 0x0f,
        0xb3, 0x0b, 0x8f, 0x97, 0x83, 0xfd, 0x7a, 0xd5, 0xcd, 0x71, 0x72, 0xb0,
        0xfa, 0x31, 0x18, 0xf0, 0x93, 0xf7, 0x7a, 0x21, 0x11, 0x23, 0xf6, 0x91,
        0x1f, 0xc6, 0x4a, 0xc3, 0x73, 0xaa, 0xb8, 0xfd, 0xb2, 0x75, 0xe1, 0x45,
        0xb1, 0x25, 0x22, 0x7a, 0x88, 0x09, 0x43, 0xb8, 0x9b, 0x35, 0xdb, 0x43,
        0x68, 0x66, 0xad, 0x60, 0x85, 0x4e, 0xae, 0x60, 0x9b, 0xb2, 0x0e, 0xb1,
        0xb0, 0xcd, 0xed, 0x06, 0xa9, 0x9a, 0xff, 0x03, 0x52, 0x52, 0x67, 0x25,
        0x1c, 0x4f, 0x4b, 0x90, 0xf8, 0x4c, 0x7e, 0x78, 0x99, 0x9a, 0x15, 0x83,
        0x90, 0x4c, 0x59, 0x9c, 0xb4, 0x88, 0x47, 0x6e, 0x8e, 0x3d, 0x50, 0x82,
        0x8c, 0xec, 0x34, 0x52, 0x46, 0x9b, 0x32, 0x7b, 0xbe, 0xa8, 0x3a, 0x72,
        0x7a, 0x1d, 0x2d, 0x4d, 0xa7, 0x26, 0x9a, 0xa8, 0x66, 0x5d, 0xa4, 0x54,
        0xe2, 0x3b, 0x11, 0x56, 0xb5, 0xd5, 0x68, 0x9e, 0x15, 0xc2, 0x69, 0x47,
        0xaa, 0xd6, 0xed, 0x58, 0x7f, 0x97, 0xdb, 0x2f, 0xc2, 0x6b, 0x98, 0xd3,
        0xd3, 0xcc, 0xaf, 0xbc, 0xb5, 0xa9, 0x1b, 0xf7, 0x60, 0x55, 0x41, 0xbe,
        0x42, 0x66, 0x71, 0xc4, 0x6d, 0x56, 0xb4, 0xc1, 0x4a, 0x99, 0x57, 0x02,
        0x05, 0xab, 0x88, 0xf9, 0x39, 0xd4, 0xf7, 0x68, 0x2c, 0xb9, 0xd5, 0x82,
        0x7a, 0x49, 0x48, 0xc7, 0xa6, 0x96, 0x4f, 0x86, 0x71, 0xb4, 0xa6, 0x6d,
        0x91, 0x42, 0xe7, 0x63, 0xa7, 0x8e, 0x86, 0xac, 0x33, 0x5b, 0x46, 0x5c,
        0xc6, 0x21, 0x36, 0x82, 0x2d, 0xb3, 0xef, 0x5d, 0x5e, 0xf6, 0x55, 0xf2,
        0x17, 0xa0, 0x93, 0x7a, 0xaf, 0x25, 0xf2, 0x10, 0x68, 0x4f, 0x6c, 0x2c,
        0x49, 0x23, 0xd0, 0x95, 0x20, 0xf1, 0x68, 0x10, 0x6b, 0x1a, 0xef, 0x4d,
        0xef, 0x6b, 0xde, 0x39, 0x26, 0x5d, 0xc5, 0xb2, 0x66, 0x31, 0xbd, 0xd3,
        0x32, 0xe9, 0x83, 0xd6, 0xc2, 0x0e, 0xe1, 0xe8, 0xff, 0x37, 0xa0, 0x46,
        0x83, 0x50, 0x6f, 0x1a, 0x1d, 0xb3, 0x48, 0x3a, 0x2b, 0x56, 0x9f, 0x18,
        0x7e, 0x77, 0x84, 0xd3, 0x66, 0xeb, 0x0f, 0xb6, 0x5a, 0xb2, 0x36, 0xda,
        0xc8, 0x42, 0xfd, 0xb9, 0x35, 0x0f, 0x9d, 0xc4, 0xff, 0x03
        ]
        XCTAssertEqual((deflated[0] >> 1) & 3, 2, "block must be dynamic Huffman")
        var reader = AFTestBitReader(bytes: deflated, position: 0)
        XCTAssertEqual(try afTestInflate(&reader), source)
    }

    func testBatchBodyRoundTripsThroughGzip() throws {
        // Port of "body of a batch round-trips through gzip".
        let raw = Array(#"{"a":1}"#.utf8)
        let decoded = try afTestGunzip([UInt8](AFGzip.encode(Data(raw))))
        XCTAssertEqual(String(decoding: decoded, as: UTF8.self), #"{"a":1}"#)
    }

    func testCorruptTrailerIsRejectedByTheTestDecoder() {
        var encoded = [UInt8](AFGzip.encode(Data("hello world".utf8)))
        encoded[encoded.count - 8] ^= 0xff
        XCTAssertThrowsError(try afTestGunzip(encoded))
    }

    #if !canImport(Compression)
    func testLinuxOutputUsesStoredBlocks() {
        // Without the Compression framework the body is one final stored block.
        let encoded = [UInt8](AFGzip.encode(Data("hello".utf8)))
        XCTAssertEqual(Array(encoded[10..<15]), [0x01, 0x05, 0x00, 0xfa, 0xff])
        XCTAssertEqual(Array(encoded[15..<20]), Array("hello".utf8))
        XCTAssertEqual(encoded.count, 10 + 5 + 5 + 8)
    }
    #endif
}
