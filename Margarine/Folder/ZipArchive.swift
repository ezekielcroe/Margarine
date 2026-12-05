import Compression
import Foundation

/// Reads files out of a ZIP archive (an EPUB is one). Read-only, in memory, no dependencies: the
/// central directory lists the entries, and each is either stored as is or compressed with deflate,
/// which Apple's Compression framework decodes. ZIP64 archives (over 4 GB) and encrypted entries
/// are not supported.
nonisolated struct ZipArchive: Sendable {
    struct Entry: Sendable {
        var path: String
        var method: UInt16
        var flags: UInt16
        var compressedSize: Int
        var size: Int
        var localHeaderOffset: Int
        var isDirectory: Bool { path.hasSuffix("/") }
        var isEncrypted: Bool { flags & 1 != 0 }
    }

    enum ZipError: LocalizedError {
        case notAZip, unsupported(String), damaged(String), missing(String)
        var errorDescription: String? {
            switch self {
            case .notAZip: "This file isn’t a ZIP archive."
            case .unsupported(let why): "This archive uses \(why), which Margarine can’t read."
            case .damaged(let path): "“\(path)” in this archive is damaged."
            case .missing(let path): "“\(path)” isn’t in this archive."
            }
        }
    }

    let data: Data
    /// Entries by path, as written in the archive ("OEBPS/text/ch01.xhtml").
    let entries: [String: Entry]
    /// Paths in the order the archive lists them.
    let paths: [String]

    init(data: Data) throws {
        self.data = data
        let bytes = data
        guard bytes.count >= 22 else { throw ZipError.notAZip }

        // The end-of-central-directory record is the last 22 bytes, plus a comment of up to 64 KB.
        let lowest = max(0, bytes.count - 22 - 65_535)
        var eocd = -1
        var i = bytes.count - 22
        while i >= lowest {
            if Self.u32(bytes, i) == 0x0605_4B50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notAZip }
        let count = Int(Self.u16(bytes, eocd + 10))
        let directorySize = Int(Self.u32(bytes, eocd + 12))
        let directoryOffset = Int(Self.u32(bytes, eocd + 16))
        if count == 0xFFFF || directoryOffset == 0xFFFF_FFFF { throw ZipError.unsupported("ZIP64") }
        guard directoryOffset + directorySize <= bytes.count else { throw ZipError.damaged("the file list") }

        var entries: [String: Entry] = [:]
        var paths: [String] = []
        var p = directoryOffset
        for _ in 0..<count {
            guard p + 46 <= bytes.count, Self.u32(bytes, p) == 0x0201_4B50 else { throw ZipError.damaged("the file list") }
            let flags = Self.u16(bytes, p + 8)
            let method = Self.u16(bytes, p + 10)
            let compressed = Int(Self.u32(bytes, p + 20))
            let size = Int(Self.u32(bytes, p + 24))
            let nameLength = Int(Self.u16(bytes, p + 28))
            let extraLength = Int(Self.u16(bytes, p + 30))
            let commentLength = Int(Self.u16(bytes, p + 32))
            let offset = Int(Self.u32(bytes, p + 42))
            guard p + 46 + nameLength <= bytes.count else { throw ZipError.damaged("the file list") }
            let nameData = bytes.subdata(in: (bytes.startIndex + p + 46)..<(bytes.startIndex + p + 46 + nameLength))
            // Bit 11 marks UTF-8 names; older tools wrote CP437, which is ASCII for the names EPUBs use.
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            let entry = Entry(path: name, method: method, flags: flags, compressedSize: compressed, size: size, localHeaderOffset: offset)
            if entries[name] == nil { paths.append(name) }
            entries[name] = entry
            p += 46 + nameLength + extraLength + commentLength
        }
        self.entries = entries
        self.paths = paths
    }

    /// The entry at `path`, matched exactly, else ignoring case (some books' links differ in case).
    func entry(_ path: String) -> Entry? {
        if let e = entries[path] { return e }
        let lower = path.lowercased()
        return entries.first(where: { $0.key.lowercased() == lower })?.value
    }

    func contains(_ path: String) -> Bool { entry(path) != nil }

    /// The uncompressed contents of the file at `path`.
    func read(_ path: String) throws -> Data {
        guard let entry = entry(path) else { throw ZipError.missing(path) }
        if entry.isEncrypted { throw ZipError.unsupported("encryption") }
        let bytes = data
        let h = entry.localHeaderOffset
        guard h + 30 <= bytes.count, Self.u32(bytes, h) == 0x0403_4B50 else { throw ZipError.damaged(path) }
        let start = h + 30 + Int(Self.u16(bytes, h + 26)) + Int(Self.u16(bytes, h + 28))
        guard start + entry.compressedSize <= bytes.count else { throw ZipError.damaged(path) }
        let raw = bytes.subdata(in: (bytes.startIndex + start)..<(bytes.startIndex + start + entry.compressedSize))
        switch entry.method {
        case 0:
            return raw
        case 8:
            return try Self.inflate(raw, size: entry.size, path: path)
        default:
            throw ZipError.unsupported("compression method \(entry.method)")
        }
    }

    func readText(_ path: String) throws -> String {
        DocumentLoader.decodeText(try read(path))
    }

    /// Raw deflate (what ZIP stores) → bytes. COMPRESSION_ZLIB is raw deflate, without zlib's header.
    private static func inflate(_ data: Data, size: Int, path: String) throws -> Data {
        if size == 0 { return Data() }
        var out = Data(count: size)
        let written = out.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(d, size, s, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw ZipError.damaged(path) }
        return out
    }

    private static func u16(_ d: Data, _ i: Int) -> UInt16 {
        let b = d.startIndex + i
        return UInt16(d[b]) | UInt16(d[b + 1]) << 8
    }

    private static func u32(_ d: Data, _ i: Int) -> UInt32 {
        let b = d.startIndex + i
        return UInt32(d[b]) | UInt32(d[b + 1]) << 8 | UInt32(d[b + 2]) << 16 | UInt32(d[b + 3]) << 24
    }
}
