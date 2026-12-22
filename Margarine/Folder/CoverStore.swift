import Foundation
import ImageIO
import UIKit

/// What the front of a book shows: its picture, or the words to set on a drawn cover.
nonisolated struct CoverFace: Sendable, Equatable {
    var title: String?
    var author: String?
    var image: UIImage?
}

/// Where a book is: a Library entry of its own, or a file in a folder there.
nonisolated struct CoverSource: Hashable, Sendable {
    var folderID: UUID
    var bookmark: Data?
    var isSample = false
    /// The book's path in its folder; nil when the Library entry is the book.
    var path: String?

    /// Names its files in Caches. All of a folder's begin with its ID, to be removed with it.
    var name: String {
        path.map { "\(folderID.uuidString)-\(String(StableHash.of($0), radix: 16))" } ?? folderID.uuidString
    }
}

extension LibraryFolder {
    /// The cover of a book in this folder, or of the entry itself.
    func cover(path: String? = nil) -> CoverSource {
        CoverSource(folderID: id, bookmark: bookmark, isSample: isSample, path: path)
    }
}

/// The covers of books. Each is read out of its EPUB once, made small, and kept in Caches until the
/// file changes. The ones shown lately stay in memory too, so scrolling back to them is instant.
final class CoverStore {
    static let shared = CoverStore()

    private final class Held {
        let face: CoverFace
        init(_ face: CoverFace) { self.face = face }
    }

    private let recent: NSCache<NSString, Held> = {
        let cache = NSCache<NSString, Held>()
        cache.countLimit = 80
        return cache
    }()

    /// The cover, if it is at hand.
    func held(_ source: CoverSource) -> CoverFace? { recent.object(forKey: source.name as NSString)?.face }

    func face(for source: CoverSource) async -> CoverFace? {
        if let held = held(source) { return held }
        guard let face = await CoverReader.face(for: source) else { return nil }
        recent.setObject(Held(face), forKey: source.name as NSString)
        return face
    }

    /// Forgets a Library entry's covers. They are looked for again when next shown.
    func forget(_ id: UUID) {
        recent.removeAllObjects() // it can't be asked for one folder's
        Task { await CoverReader.removeFiles(for: id) }
    }
}

/// The reading and the files behind `CoverStore`, off the main thread.
nonisolated private enum CoverReader {
    /// Kept beside the picture, so a cover shows without unzipping its book.
    struct Card: Codable {
        var modified: Date?
        var title: String?
        var author: String?
        var hasImage: Bool
    }

    /// Enough for the widest cover on screen at 3x: the finishing screen's, and those on a shelf.
    static func maxPixels(_ source: CoverSource) -> Int { source.path == nil ? 700 : 480 }

    static var directory: URL { URL.cachesDirectory.appending(path: "Covers", directoryHint: .isDirectory) }
    static func cardURL(_ name: String) -> URL { directory.appending(path: "\(name).json") }
    static func imageURL(_ name: String) -> URL { directory.appending(path: "\(name).jpg") }

    @concurrent static func face(for source: CoverSource) async -> CoverFace? {
        // Scrolled past before its turn came.
        guard !Task.isCancelled else { return nil }
        let name = source.name
        let card = (try? Data(contentsOf: cardURL(name))).flatMap { try? JSONDecoder().decode(Card.self, from: $0) }
        // A book that has moved away, or gone back to iCloud, keeps the cover it had.
        guard let root = try? FolderAccess.root(bookmark: source.bookmark, isSample: source.isSample) else {
            return card.flatMap { saved($0, name: name) }
        }
        let accessing = root.startAccessingSecurityScopedResource()
        defer { if accessing { root.stopAccessingSecurityScopedResource() } }
        let file = source.path.map { FolderAccess.file(atRelativePath: $0, in: root) } ?? root
        guard let url = file,
              let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .ubiquitousItemDownloadingStatusKey]) else {
            return card.flatMap { saved($0, name: name) }
        }
        if let card, source.isSample || card.modified == values.contentModificationDate, let face = saved(card, name: name) { return face }
        if let status = values.ubiquitousItemDownloadingStatus, status == .notDownloaded { return card.flatMap { saved($0, name: name) } }

        guard let data = try? DocumentLoader.readData(at: url), let book = try? EpubBook(data: data) else { return nil }
        let pixels = maxPixels(source)
        let image = book.outline.cover.flatMap { try? book.zip.read($0) }.flatMap { thumbnail($0, maxPixels: pixels) }
        let face = CoverFace(title: book.outline.ownTitle, author: book.outline.authors.first, image: image)
        save(face, name: name, modified: values.contentModificationDate)
        return face
    }

    /// Nil when the picture the card promises has been cleared from Caches.
    private static func saved(_ card: Card, name: String) -> CoverFace? {
        let image = card.hasImage ? UIImage(contentsOfFile: imageURL(name).path(percentEncoded: false)) : nil
        if card.hasImage && image == nil { return nil }
        return CoverFace(title: card.title, author: card.author, image: image?.preparingForDisplay() ?? image)
    }

    private static func save(_ face: CoverFace, name: String, modified: Date?) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var card = Card(modified: modified, title: face.title, author: face.author, hasImage: false)
        if let data = face.image?.jpegData(compressionQuality: 0.88) {
            do {
                try data.write(to: imageURL(name), options: .atomic)
                card.hasImage = true
            } catch {
                return // no room for the picture: read it from the book again next time
            }
        }
        try? JSONEncoder().encode(card).write(to: cardURL(name), options: .atomic)
    }

    @concurrent static func removeFiles(for id: UUID) async {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix(id.uuidString) { try? FileManager.default.removeItem(at: file) }
    }

    private static func thumbnail(_ data: Data, maxPixels: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}
