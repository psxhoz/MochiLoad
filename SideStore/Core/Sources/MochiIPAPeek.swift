//
//  MochiIPAPeek.swift
//  MochiLoad
//
//  Reads an online .ipa's Info.plist (bundle ID, name, version) without downloading the whole
//  app: a zip keeps its table of contents at the end, so only three small pieces are fetched.
//  Used to turn GitHub releases into a source. Results are cached per file.
//

import Foundation
import Compression

enum MochiIPAPeekError: LocalizedError
{
    case notAnApp
    case unreadable

    var errorDescription: String? {
        switch self
        {
        case .notAnApp: return NSLocalizedString("That file isn't an iPhone app.", comment: "")
        case .unreadable: return NSLocalizedString("MochiLoad couldn't read that app file.", comment: "")
        }
    }
}

enum MochiIPAPeek
{
    struct Info: Codable, Equatable
    {
        var bundleIdentifier: String
        var name: String
        var version: String
        var buildVersion: String
        var minOSVersion: String?
        var privacy: [String: String]
    }

    private static let cacheKey = "mochi.ipaInfoCache"
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    static func cachedInfo(for url: URL, size: Int64) -> Info?
    {
        guard let cache = UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: Data],
              let data = cache["\(url.absoluteString)#\(size)"] else { return nil }
        return try? JSONDecoder().decode(Info.self, from: data)
    }

    private static func store(_ info: Info, for url: URL, size: Int64)
    {
        var cache = UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: Data] ?? [:]
        if cache.count > 200 { cache.removeAll() } // keep it small
        cache["\(url.absoluteString)#\(size)"] = try? JSONEncoder().encode(info)
        UserDefaults.standard.set(cache, forKey: cacheKey)
    }

    /// The app's Info.plist values. `size` is the file size in bytes (GitHub lists it for every file).
    static func info(for url: URL, size: Int64) async throws -> Info
    {
        if !url.isFileURL, let cached = self.cachedInfo(for: url, size: size) { return cached }

        let plist = try await self.readInfoPlist(url: url, size: size)
        guard let bundleID = plist["CFBundleIdentifier"] as? String, !bundleID.isEmpty else { throw MochiIPAPeekError.notAnApp }

        let name = (plist["CFBundleDisplayName"] as? String) ?? (plist["CFBundleName"] as? String) ?? url.deletingPathExtension().lastPathComponent
        let version = (plist["CFBundleShortVersionString"] as? String) ?? "1.0"
        let build = (plist["CFBundleVersion"] as? String) ?? version
        var privacy: [String: String] = [:]
        for (key, value) in plist where key.hasPrefix("NS") && key.hasSuffix("UsageDescription")
        {
            if let text = value as? String, !text.isEmpty { privacy[key] = text }
        }

        let info = Info(bundleIdentifier: bundleID, name: name, version: version, buildVersion: build,
                        minOSVersion: plist["MinimumOSVersion"] as? String, privacy: privacy)
        if !url.isFileURL { self.store(info, for: url, size: size) }
        return info
    }

    /// Info.plist values of an .ipa on this iPhone.
    static func info(forLocalFile url: URL) async throws -> Info
    {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        return try await self.info(for: url, size: size)
    }

    // MARK: - Zip reading

    private static func readInfoPlist(url: URL, size: Int64) async throws -> [String: Any]
    {
        guard size > 22 else { throw MochiIPAPeekError.unreadable }

        // 1. End of central directory (the last 64 KB is always enough).
        let tailLength = min(size, 65_557 + 20 + 56)
        let tail = try await self.fetch(url, from: size - tailLength, length: tailLength, totalSize: size)
        guard let eocd = self.lastIndex(of: [0x50, 0x4b, 0x05, 0x06], in: tail) else { throw MochiIPAPeekError.notAnApp }

        var directorySize = Int64(tail.le32(eocd + 12))
        var directoryOffset = Int64(tail.le32(eocd + 16))

        // Zip64 (apps over 4 GB).
        if directoryOffset == 0xFFFF_FFFF || directorySize == 0xFFFF_FFFF,
           eocd >= 20, tail.le32(eocd - 20) == 0x07064b50
        {
            let recordOffset = Int64(tail.le64(eocd - 20 + 8))
            let record = try await self.fetch(url, from: recordOffset, length: 56, totalSize: size)
            guard record.count >= 56, record.le32(0) == 0x06064b50 else { throw MochiIPAPeekError.unreadable }
            directorySize = Int64(record.le64(40))
            directoryOffset = Int64(record.le64(48))
        }

        guard directorySize > 0, directorySize < 64_000_000, directoryOffset + directorySize <= size else { throw MochiIPAPeekError.unreadable }

        // 2. The table of contents: find Payload/<App>.app/Info.plist.
        let directory = try await self.fetch(url, from: directoryOffset, length: directorySize, totalSize: size)
        guard let entry = self.findInfoPlistEntry(in: directory) else { throw MochiIPAPeekError.notAnApp }

        // 3. The file itself.
        let headerGuess = Int64(30 + 1024)
        let chunk = try await self.fetch(url, from: entry.localHeaderOffset, length: min(headerGuess + entry.compressedSize, size - entry.localHeaderOffset), totalSize: size)
        guard chunk.count >= 30, chunk.le32(0) == 0x04034b50 else { throw MochiIPAPeekError.unreadable }
        let dataStart = 30 + Int(chunk.le16(26)) + Int(chunk.le16(28))
        guard dataStart + Int(entry.compressedSize) <= chunk.count else { throw MochiIPAPeekError.unreadable }
        let compressed = chunk.subdata(in: dataStart ..< dataStart + Int(entry.compressedSize))

        let plistData: Data
        switch entry.method
        {
        case 0: plistData = compressed
        case 8: plistData = try self.inflate(compressed, expectedSize: Int(entry.uncompressedSize))
        default: throw MochiIPAPeekError.unreadable
        }

        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else { throw MochiIPAPeekError.unreadable }
        return plist
    }

    private struct Entry
    {
        var method: UInt16
        var compressedSize: Int64
        var uncompressedSize: Int64
        var localHeaderOffset: Int64
    }

    private static func findInfoPlistEntry(in directory: Data) -> Entry?
    {
        var best: (depth: Int, entry: Entry)?
        var position = 0
        while position + 46 <= directory.count, directory.le32(position) == 0x02014b50
        {
            let method = directory.le16(position + 10)
            var compressedSize = Int64(directory.le32(position + 20))
            var uncompressedSize = Int64(directory.le32(position + 24))
            let nameLength = Int(directory.le16(position + 28))
            let extraLength = Int(directory.le16(position + 30))
            let commentLength = Int(directory.le16(position + 32))
            var localHeaderOffset = Int64(directory.le32(position + 42))

            let nameStart = position + 46
            guard nameStart + nameLength + extraLength <= directory.count else { break }
            let name = String(decoding: directory.subdata(in: nameStart ..< nameStart + nameLength), as: UTF8.self)

            // Zip64 sizes and offsets live in an extra field.
            if compressedSize == 0xFFFF_FFFF || uncompressedSize == 0xFFFF_FFFF || localHeaderOffset == 0xFFFF_FFFF
            {
                var extra = nameStart + nameLength
                let extraEnd = extra + extraLength
                while extra + 4 <= extraEnd
                {
                    let id = directory.le16(extra)
                    let length = Int(directory.le16(extra + 2))
                    if id == 0x0001
                    {
                        var field = extra + 4
                        if uncompressedSize == 0xFFFF_FFFF, field + 8 <= extraEnd { uncompressedSize = Int64(directory.le64(field)); field += 8 }
                        if compressedSize == 0xFFFF_FFFF, field + 8 <= extraEnd { compressedSize = Int64(directory.le64(field)); field += 8 }
                        if localHeaderOffset == 0xFFFF_FFFF, field + 8 <= extraEnd { localHeaderOffset = Int64(directory.le64(field)) }
                        break
                    }
                    extra += 4 + length
                }
            }

            // Payload/Name.app/Info.plist (the main app, not an extension or framework).
            let parts = name.split(separator: "/", omittingEmptySubsequences: false)
            if parts.count == 3, parts[0] == "Payload", parts[1].hasSuffix(".app"), parts[2] == "Info.plist"
            {
                let entry = Entry(method: method, compressedSize: compressedSize, uncompressedSize: uncompressedSize, localHeaderOffset: localHeaderOffset)
                if best == nil || parts.count < best!.depth { best = (parts.count, entry) }
            }

            position = nameStart + nameLength + extraLength + commentLength
        }
        return best?.entry
    }

    private static func inflate(_ data: Data, expectedSize: Int) throws -> Data
    {
        guard expectedSize > 0, expectedSize < 32_000_000 else { throw MochiIPAPeekError.unreadable }
        var output = Data(count: expectedSize)
        let written = output.withUnsafeMutableBytes { (outBuffer: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (inBuffer: UnsafeRawBufferPointer) -> Int in
                guard let outBase = outBuffer.bindMemory(to: UInt8.self).baseAddress,
                      let inBase = inBuffer.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                // COMPRESSION_ZLIB is raw DEFLATE, exactly what zip uses.
                return compression_decode_buffer(outBase, expectedSize, inBase, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { throw MochiIPAPeekError.unreadable }
        return output.prefix(written)
    }

    private static func lastIndex(of signature: [UInt8], in data: Data) -> Int?
    {
        guard data.count >= 22 else { return nil }
        var index = data.count - 22
        while index >= 0
        {
            if data[data.startIndex + index] == signature[0], data[data.startIndex + index + 1] == signature[1],
               data[data.startIndex + index + 2] == signature[2], data[data.startIndex + index + 3] == signature[3]
            {
                return index
            }
            index -= 1
        }
        return nil
    }

    /// Fetches a byte range. Falls back to slicing if the server sends the whole file.
    private static func fetch(_ url: URL, from offset: Int64, length: Int64, totalSize: Int64) async throws -> Data
    {
        guard length > 0 else { return Data() }
        if url.isFileURL
        {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(offset))
            return try handle.read(upToCount: Int(length)) ?? Data()
        }
        var request = URLRequest(url: url)
        request.setValue("bytes=\(offset)-\(offset + length - 1)", forHTTPHeaderField: "Range")
        request.setValue("MochiLoad", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await self.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 206 { return Data(data) }
        if status == 200, Int64(data.count) == totalSize
        {
            return data.subdata(in: Int(offset) ..< Int(offset + length))
        }
        throw MochiIPAPeekError.unreadable
    }
}

private extension Data
{
    func le16(_ offset: Int) -> UInt16
    {
        guard offset + 2 <= self.count else { return 0 }
        let base = self.startIndex + offset
        return UInt16(self[base]) | UInt16(self[base + 1]) << 8
    }

    func le32(_ offset: Int) -> UInt32
    {
        guard offset + 4 <= self.count else { return 0 }
        let base = self.startIndex + offset
        return UInt32(self[base]) | UInt32(self[base + 1]) << 8 | UInt32(self[base + 2]) << 16 | UInt32(self[base + 3]) << 24
    }

    func le64(_ offset: Int) -> UInt64
    {
        UInt64(self.le32(offset)) | UInt64(self.le32(offset + 4)) << 32
    }
}
