//
//  MochiZip.swift
//  MochiLoad
//
//  A small, forgiving zip reader for certificate zips (a few KB): reads every file straight into
//  memory. Handles zips made by macOS, Windows, websites and the Files app, including the
//  "data descriptor" kind where sizes are only listed at the end.
//

import Foundation
import Compression

enum MochiZip
{
    struct Entry
    {
        var path: String
        var data: Data

        var name: String { (self.path as NSString).lastPathComponent }
        var pathExtension: String { (self.path as NSString).pathExtension.lowercased() }
    }

    /// Every file in the zip (folders and macOS "__MACOSX" leftovers are skipped).
    static func entries(in data: Data) throws -> [Entry]
    {
        let bytes = [UInt8](data)
        guard let eocd = self.findEndOfCentralDirectory(bytes) else { throw MochiPaidCertificateError.unreadableZip }

        var count = Int(self.le16(bytes, eocd + 10))
        var directoryOffset = Int(self.le32(bytes, eocd + 16))

        // Zip64
        if (count == 0xFFFF || directoryOffset == 0xFFFF_FFFF), eocd >= 20, self.le32(bytes, eocd - 20) == 0x07064b50
        {
            let record = Int(self.le64(bytes, eocd - 20 + 8))
            if record + 56 <= bytes.count, self.le32(bytes, record) == 0x06064b50
            {
                count = Int(self.le64(bytes, record + 32))
                directoryOffset = Int(self.le64(bytes, record + 48))
            }
        }

        var entries: [Entry] = []
        var position = directoryOffset
        for _ in 0 ..< count
        {
            guard position + 46 <= bytes.count, self.le32(bytes, position) == 0x02014b50 else { break }

            let flags = self.le16(bytes, position + 8)
            let method = self.le16(bytes, position + 10)
            var compressedSize = Int(self.le32(bytes, position + 20))
            var uncompressedSize = Int(self.le32(bytes, position + 24))
            let nameLength = Int(self.le16(bytes, position + 28))
            let extraLength = Int(self.le16(bytes, position + 30))
            let commentLength = Int(self.le16(bytes, position + 32))
            var localOffset = Int(self.le32(bytes, position + 42))

            let nameStart = position + 46
            guard nameStart + nameLength + extraLength <= bytes.count else { break }
            let nameBytes = Array(bytes[nameStart ..< nameStart + nameLength])
            // Bit 11 = UTF-8 names; older zips use the DOS code page, which is ASCII for normal names.
            let path = (flags & 0x0800) != 0 ? String(decoding: nameBytes, as: UTF8.self)
                                             : (String(bytes: nameBytes, encoding: .utf8) ?? String(bytes: nameBytes, encoding: .isoLatin1) ?? "")

            if compressedSize == 0xFFFF_FFFF || uncompressedSize == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF
            {
                var extra = nameStart + nameLength
                let extraEnd = extra + extraLength
                while extra + 4 <= extraEnd
                {
                    let id = self.le16(bytes, extra)
                    let length = Int(self.le16(bytes, extra + 2))
                    if id == 0x0001
                    {
                        var field = extra + 4
                        if uncompressedSize == 0xFFFF_FFFF { uncompressedSize = Int(self.le64(bytes, field)); field += 8 }
                        if compressedSize == 0xFFFF_FFFF { compressedSize = Int(self.le64(bytes, field)); field += 8 }
                        if localOffset == 0xFFFF_FFFF { localOffset = Int(self.le64(bytes, field)) }
                        break
                    }
                    extra += 4 + length
                }
            }

            position = nameStart + nameLength + extraLength + commentLength

            let normalized = path.replacingOccurrences(of: "\\", with: "/")
            guard !normalized.hasSuffix("/"),
                  !normalized.hasPrefix("__MACOSX"),
                  !(normalized as NSString).lastPathComponent.hasPrefix("._"),
                  (normalized as NSString).lastPathComponent != ".DS_Store"
            else { continue }

            // The local header has its own name/extra lengths.
            guard localOffset + 30 <= bytes.count, self.le32(bytes, localOffset) == 0x04034b50 else { continue }
            let dataStart = localOffset + 30 + Int(self.le16(bytes, localOffset + 26)) + Int(self.le16(bytes, localOffset + 28))
            guard dataStart + compressedSize <= bytes.count else { continue }
            let compressed = Data(bytes[dataStart ..< dataStart + compressedSize])

            let contents: Data?
            switch method
            {
            case 0: contents = compressed
            case 8: contents = self.inflate(compressed, expectedSize: uncompressedSize)
            default: contents = nil // encrypted or unusual compression
            }
            if let contents { entries.append(Entry(path: normalized, data: contents)) }
        }

        guard !entries.isEmpty else { throw MochiPaidCertificateError.unreadableZip }
        return entries
    }

    private static func findEndOfCentralDirectory(_ bytes: [UInt8]) -> Int?
    {
        guard bytes.count >= 22 else { return nil }
        let lowest = max(0, bytes.count - 22 - 65_535)
        var index = bytes.count - 22
        while index >= lowest
        {
            if bytes[index] == 0x50, bytes[index + 1] == 0x4b, bytes[index + 2] == 0x05, bytes[index + 3] == 0x06 { return index }
            index -= 1
        }
        return nil
    }

    private static func inflate(_ data: Data, expectedSize: Int) -> Data?
    {
        guard expectedSize >= 0, expectedSize < 64_000_000 else { return nil }
        if expectedSize == 0 { return Data() }
        var output = Data(count: expectedSize)
        let written = output.withUnsafeMutableBytes { (outBuffer: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (inBuffer: UnsafeRawBufferPointer) -> Int in
                guard let outBase = outBuffer.bindMemory(to: UInt8.self).baseAddress,
                      let inBase = inBuffer.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(outBase, expectedSize, inBase, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return output.prefix(written)
    }

    private static func le16(_ bytes: [UInt8], _ offset: Int) -> UInt16
    {
        guard offset >= 0, offset + 2 <= bytes.count else { return 0 }
        return UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func le32(_ bytes: [UInt8], _ offset: Int) -> UInt32
    {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }

    private static func le64(_ bytes: [UInt8], _ offset: Int) -> UInt64
    {
        UInt64(self.le32(bytes, offset)) | UInt64(self.le32(bytes, offset + 4)) << 32
    }
}
