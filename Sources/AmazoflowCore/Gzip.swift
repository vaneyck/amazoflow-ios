import Foundation
#if canImport(Compression)
import Compression
#endif

/// gzip encoding for batch bodies (RFC 1952), port of `GZipCodec().encode` in sync_client.dart.
///
/// The header and the CRC-32 / ISIZE trailer are written here. The DEFLATE body comes from the
/// `Compression` framework (`COMPRESSION_ZLIB`, raw DEFLATE) where it exists. Elsewhere (Linux) it
/// is stored (uncompressed) DEFLATE blocks, which is still a valid gzip stream.
public enum AFGzip {
    /// Returns a gzip stream of `data`: 10-byte header, DEFLATE data, CRC-32 and ISIZE (both little
    /// endian). The output decompresses to `data` with any conforming gunzip.
    public static func encode(_ data: Data) -> Data {
        let input = [UInt8](data)
        let body = deflate(input)
        var out = [UInt8]()
        out.reserveCapacity(body.count + 18)
        // ID1, ID2, CM = deflate, FLG = 0, MTIME = 0 (4 bytes), XFL = 0, OS = 255 (unknown).
        out.append(contentsOf: [0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff])
        out.append(contentsOf: body)
        appendLittleEndian(crc32(input), to: &out)
        appendLittleEndian(UInt32(truncatingIfNeeded: input.count), to: &out)
        return Data(out)
    }

    /// Raw DEFLATE of `input`: `Compression` output when available, stored blocks otherwise.
    static func deflate(_ input: [UInt8]) -> [UInt8] {
        #if canImport(Compression)
        if !input.isEmpty, let packed = compressRaw(input) {
            return packed
        }
        #endif
        return storedBlocks(input)
    }

    #if canImport(Compression)
    /// Raw DEFLATE through `COMPRESSION_ZLIB`. Returns nil when the framework produced nothing, so
    /// the caller falls back to stored blocks.
    private static func compressRaw(_ input: [UInt8]) -> [UInt8]? {
        var output = [UInt8](repeating: 0, count: input.count + input.count / 8 + 1024)
        let written = input.withUnsafeBufferPointer { src in
            output.withUnsafeMutableBufferPointer { dst in
                compression_encode_buffer(dst.baseAddress!, dst.count,
                                          src.baseAddress!, src.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return Array(output.prefix(written))
    }
    #endif

    /// DEFLATE stored blocks (BTYPE 00) of at most 65535 bytes each. An empty input gives one final
    /// empty block.
    static func storedBlocks(_ input: [UInt8]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(input.count + 5 * (input.count / 65535 + 1))
        var offset = 0
        repeat {
            let length = min(65535, input.count - offset)
            let isFinal = offset + length == input.count
            // Block header byte: BFINAL in bit 0, BTYPE 00, rest of the byte is padding.
            out.append(isFinal ? 0x01 : 0x00)
            out.append(UInt8(length & 0xff))
            out.append(UInt8(length >> 8))
            let complement = ~length & 0xffff
            out.append(UInt8(complement & 0xff))
            out.append(UInt8(complement >> 8))
            out.append(contentsOf: input[offset..<(offset + length)])
            offset += length
        } while offset < input.count
        return out
    }

    /// CRC-32 (IEEE 802.3, reflected polynomial 0xEDB88320) as used by gzip.
    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xffff_ffff
        for byte in bytes {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xff)] ^ (crc >> 8)
        }
        return crc ^ 0xffff_ffff
    }

    private static let crcTable: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) != 0 ? (0xedb8_8320 ^ (value >> 1)) : (value >> 1)
        }
        return value
    }

    private static func appendLittleEndian(_ value: UInt32, to out: inout [UInt8]) {
        out.append(UInt8(value & 0xff))
        out.append(UInt8((value >> 8) & 0xff))
        out.append(UInt8((value >> 16) & 0xff))
        out.append(UInt8(value >> 24))
    }
}
