import Foundation
import ImageIO
import Observation
import UIKit

/// What the front of a book shows: its picture, or the words to set on a drawn cover.
nonisolated struct CoverFace: Sendable, Equatable {
    var title: String?
    var author: String?
    var image: UIImage?
}

/// The covers of the books in the Library. Each is read out of its EPUB once, made small, and kept
/// in Caches until the file changes. Folders have no face here: their covers are drawn from the name.
@Observable
final class CoverStore {
    static let shared = CoverStore()

    private(set) var faces: [UUID: CoverFace] = [:]

    func load(_ folder: LibraryFolder) async {
        guard folder.isBook, let bookmark = folder.bookmark else { return }
        let id = folder.id
        let face = await Task.detached(priority: .userInitiated) { CoverReader.face(id: id, bookmark: bookmark) }.value
        guard let face else { return }
        if faces[id] != face { faces[id] = face }
        if let title = face.title, folder.bookTitle != title { folder.bookTitle = title }
    }

    func forget(_ id: UUID) {
        faces[id] = nil
        Task.detached(priority: .utility) { CoverReader.removeFiles(for: id) }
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

    /// Enough for the widest cover on screen at 3x.
    static let maxPixels = 900

    static var directory: URL { URL.cachesDirectory.appending(path: "Covers", directoryHint: .isDirectory) }
    static func cardURL(_ id: UUID) -> URL { directory.appending(path: "\(id.uuidString).json") }
    static func imageURL(_ id: UUID) -> URL { directory.appending(path: "\(id.uuidString).jpg") }

    static func face(id: UUID, bookmark: Data) -> CoverFace? {
        let card = (try? Data(contentsOf: cardURL(id))).flatMap { try? JSONDecoder().decode(Card.self, from: $0) }
        // A book that has moved away, or gone back to iCloud, keeps the cover it had.
        guard let url = try? FolderAccess.resolve(bookmark).url else { return card.flatMap { saved($0, id: id) } }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .ubiquitousItemDownloadingStatusKey]) else {
            return card.flatMap { saved($0, id: id) }
        }
        if let card, card.modified == values.contentModificationDate, let face = saved(card, id: id) { return face }
        if let status = values.ubiquitousItemDownloadingStatus, status == .notDownloaded { return card.flatMap { saved($0, id: id) } }

        guard let data = try? DocumentLoader.readData(at: url), let book = try? EpubBook(data: data) else { return nil }
        let image = book.outline.cover.flatMap { try? book.zip.read($0) }.flatMap(thumbnail)
        let face = CoverFace(title: book.outline.ownTitle, author: book.outline.authors.first, image: image)
        save(face, id: id, modified: values.contentModificationDate)
        return face
    }

    /// Nil when the picture the card promises has been cleared from Caches.
    private static func saved(_ card: Card, id: UUID) -> CoverFace? {
        let image = card.hasImage ? UIImage(contentsOfFile: imageURL(id).path(percentEncoded: false)) : nil
        if card.hasImage && image == nil { return nil }
        return CoverFace(title: card.title, author: card.author, image: image?.preparingForDisplay() ?? image)
    }

    private static func save(_ face: CoverFace, id: UUID, modified: Date?) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var card = Card(modified: modified, title: face.title, author: face.author, hasImage: false)
        if let data = face.image?.jpegData(compressionQuality: 0.88) {
            do {
                try data.write(to: imageURL(id), options: .atomic)
                card.hasImage = true
            } catch {
                return // no room for the picture: read it from the book again next time
            }
        }
        try? JSONEncoder().encode(card).write(to: cardURL(id), options: .atomic)
    }

    static func removeFiles(for id: UUID) {
        try? FileManager.default.removeItem(at: cardURL(id))
        try? FileManager.default.removeItem(at: imageURL(id))
    }

    private static func thumbnail(_ data: Data) -> UIImage? {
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
