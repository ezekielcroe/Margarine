import Foundation
import Observation

struct BackEntry: Equatable {
    var path: String
    var position: ReaderPosition?
}

/// An open folder: its access scope, its tree, and where the reader is within it.
@Observable
final class FolderSession {
    let folder: LibraryFolder
    private(set) var tree: FolderTree?
    var currentPath: String?
    var backStack: [BackEntry] = []
    var errorMessage: String?
    private(set) var isLoading = true

    @ObservationIgnored private(set) var rootURL: URL?
    @ObservationIgnored private var isAccessing = false

    init(folder: LibraryFolder) {
        self.folder = folder
    }

    func open() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let url = try resolveRoot()
            rootURL = url
            tree = await Task.detached(priority: .userInitiated) { FolderScanner.scan(root: url) }.value
            if tree?.documents.isEmpty ?? true {
                errorMessage = "There are no Markdown files in “\(folder.name)” or its subfolders."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Rescan after returning to the foreground, so added/renamed files show up.
    func refresh() async {
        guard let url = rootURL else { return }
        tree = await Task.detached(priority: .utility) { FolderScanner.scan(root: url) }.value
    }

    func close() {
        if isAccessing, let rootURL {
            rootURL.stopAccessingSecurityScopedResource()
            isAccessing = false
        }
    }

    private func resolveRoot() throws -> URL {
        if folder.isSample { return try FolderAccess.installSamples() }
        guard let bookmark = folder.bookmark else { throw FolderAccessError.missingBookmark }
        let (url, stale) = try FolderAccess.resolve(bookmark)
        isAccessing = url.startAccessingSecurityScopedResource()
        if stale, let fresh = try? FolderAccess.bookmark(for: url) {
            folder.bookmark = fresh
        }
        return url
    }

    // MARK: Documents

    var documents: [String] { tree?.documents ?? [] }

    var initialPath: String? {
        if let last = folder.lastDocumentPath, documents.contains(last) { return last }
        return documents.first
    }

    func contains(_ path: String) -> Bool { documents.contains(path) }

    func next(after path: String) -> String? {
        guard let i = documents.firstIndex(of: path), i + 1 < documents.count else { return nil }
        return documents[i + 1]
    }

    func previous(before path: String) -> String? {
        guard let i = documents.firstIndex(of: path), i > 0 else { return nil }
        return documents[i - 1]
    }

    func title(for path: String) -> String {
        FolderScanner.title(forFileName: (path as NSString).lastPathComponent)
    }

    func read(_ path: String) async throws -> String {
        guard let root = rootURL else { throw FolderAccessError.missingBookmark }
        let url = root.appending(path: path)
        return try await Task.detached(priority: .userInitiated) { try DocumentLoader.readText(at: url) }.value
    }
}
