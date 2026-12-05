import Foundation
import Observation
import SwiftData

/// Keeps a Markdown export of each folder's annotations up to date in a folder the reader chose (an
/// Obsidian vault, say), with no share sheet. Each Library folder has one file there, named after it,
/// replaced a moment after every change, so there is never a second copy. Nothing is written into the
/// folders being read.
@Observable
final class AutoExport {
    static let shared = AutoExport()

    private static let enabledKey = "autoExportEnabled"
    private static let bookmarkKey = "autoExportFolder"

    var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: Self.enabledKey) }
    }
    private(set) var destinationName: String?
    /// The last problem writing, shown in Settings until a write works.
    private(set) var lastError: String?
    private(set) var lastWritten: Date?

    @ObservationIgnored private var pending: Task<Void, Never>?

    init() {
        enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        destinationName = destination()?.lastPathComponent
    }

    var isActive: Bool { enabled && destinationName != nil }

    func setDestination(_ url: URL) throws {
        let bookmark = try FolderAccess.bookmark(for: url)
        UserDefaults.standard.set(bookmark, forKey: Self.bookmarkKey)
        destinationName = url.lastPathComponent
        lastError = nil
    }

    private func destination() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey),
              let (url, stale) = try? FolderAccess.resolve(data) else { return nil }
        if stale, let fresh = try? FolderAccess.bookmark(for: url) { UserDefaults.standard.set(fresh, forKey: Self.bookmarkKey) }
        return url
    }

    /// Writes the folder's export shortly, once changes have settled.
    func schedule(folder: LibraryFolder, session: FolderSession, context: ModelContext,
                  options: AnnotationExport.MarkdownOptions) {
        guard isActive else { return }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await write(folder: folder, session: session, context: context, options: options)
        }
    }

    private func write(folder: LibraryFolder, session: FolderSession, context: ModelContext,
                       options: AnnotationExport.MarkdownOptions) async {
        guard let target = destination() else {
            lastError = "Margarine can no longer reach the export folder. Choose it again."
            return
        }
        let accessing = target.startAccessingSecurityScopedResource()
        defer { if accessing { target.stopAccessingSecurityScopedResource() } }
        // Never write into the folder being read: Margarine doesn't change your documents.
        if let root = session.rootURL?.standardizedFileURL.path(percentEncoded: false),
           target.standardizedFileURL.path(percentEncoded: false).hasPrefix(root) {
            lastError = "The export folder is inside “\(folder.name)”, which Margarine only reads. Choose a folder outside it."
            return
        }
        let file = target.appending(path: "\(Self.fileName(for: folder)).md")
        guard let snapshot = await AnnotationExporter.snapshot(scope: .folder, folder: folder, currentPath: nil,
                                                               session: session, context: context) else {
            // Nothing left to export: remove an earlier file rather than leave stale notes behind.
            try? coordinatedDelete(file)
            return
        }
        do {
            try coordinatedWrite(Data(snapshot.markdown(options: options).utf8), to: file)
            lastError = nil
            lastWritten = .now
        } catch {
            lastError = "Couldn’t write “\(file.lastPathComponent)”: \(error.localizedDescription)"
        }
    }

    static func fileName(for folder: LibraryFolder) -> String {
        let cleaned = folder.name.components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|").union(.newlines))
            .joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return "\(cleaned.isEmpty ? "Margarine" : cleaned) – Annotations"
    }

    private func coordinatedWrite(_ data: Data, to url: URL) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { url in
            do { try data.write(to: url, options: .atomic) } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError { throw error }
    }

    private func coordinatedDelete(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { url in
            try? FileManager.default.removeItem(at: url)
        }
        if let coordinationError { throw coordinationError }
    }
}
