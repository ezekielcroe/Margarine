import Foundation
import Observation

/// A place to come back to after following a link, a footnote, a search result or a contents entry.
struct BackEntry: Equatable {
    var path: String
    var position: ReaderPosition?
    /// Where it was, for the Back button: "Heading · ¶12".
    var label: String?
}

/// An open folder: its access scope, its tree, and where the reader is within it.
@Observable
final class FolderSession {
    let folder: LibraryFolder
    private(set) var tree: FolderTree? {
        didSet {
            spans = [:]
            folderSpan = nil
            if let tree { ShelfStore.shared.update(folder.id, tree: tree) }
        }
    }
    var currentPath: String?
    var backStack: [BackEntry] = []
    var errorMessage: String?
    private(set) var isLoading = true
    /// Front-matter titles by path, for files whose title differs from their file name. Filled by
    /// `loadFrontMatterTitles()` only when the reader turns that option on.
    private(set) var frontMatterTitles: [String: String] = [:]
    /// Each Markdown file's headings, for the Contents panel. Filled by `loadHeadings()`.
    private(set) var headings: [String: [MarkdownOutline.Heading]] = [:]
    @ObservationIgnored private var headingsLoaded = false

    @ObservationIgnored private var spans: [String: ReadingSpan] = [:]
    @ObservationIgnored private var folderSpan: ReadingSpan?

    @ObservationIgnored private(set) var rootURL: URL?
    @ObservationIgnored private var isAccessing = false

    init(folder: LibraryFolder) {
        self.folder = folder
    }

    func open() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        close() // when trying again: each start of folder access needs its own stop
        do {
            // The samples are unpacked off the main thread; a user folder only needs its bookmark resolved.
            let url = folder.isSample
                ? try await Task.detached(priority: .userInitiated) { try FolderAccess.installSamples() }.value
                : try resolveRoot()
            rootURL = url
            tree = await Task.detached(priority: .userInitiated) { FolderScanner.scan(root: url) }.value
            if folder.isBook {
                // Scanning has just read the outline, so this doesn't open the book again.
                let outline = await Task.detached(priority: .userInitiated) { try? EpubCache.shared.outline(at: url) }.value
                if let title = outline?.ownTitle, folder.bookTitle != title { folder.bookTitle = title }
            }
            if tree?.documents.isEmpty ?? true {
                errorMessage = "There are no Markdown files or EPUB books in “\(folder.displayTitle)” or its subfolders. Add some in the Files app, then try again."
            }
        } catch {
            errorMessage = "Margarine can no longer reach “\(folder.displayTitle)”. If it was moved or renamed, remove it from your Library and add it again."
        }
    }

    /// Rescan after returning to the foreground, so added/renamed files show up.
    func refresh() async {
        guard let url = rootURL else { return }
        tree = await Task.detached(priority: .utility) { FolderScanner.scan(root: url) }.value
        headingsLoaded = false // files may have changed: read their headings again when asked
    }

    var contents: [ContentsNode] { tree?.contents ?? [] }

    /// Reads the headings of every downloaded Markdown file (not book chapters: a book's own
    /// contents name its sections). Files still in iCloud are skipped rather than downloaded.
    func loadHeadings() async {
        guard !headingsLoaded, let root = rootURL else { return }
        headingsLoaded = true
        let paths = documents.filter { FolderScanner.isMarkdown($0) && !isInBook($0) }.prefix(2_000)
        let found = await Task.detached(priority: .utility) { () -> [String: [MarkdownOutline.Heading]] in
            var out: [String: [MarkdownOutline.Heading]] = [:]
            for path in paths {
                if let url = DocumentSource.backingFile(path, in: root),
                   let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
                   status != .current { continue }
                guard let text = try? DocumentSource.text(path, in: root) else { continue }
                out[path] = MarkdownOutline.headings(in: text)
            }
            return out
        }.value
        if found != headings { headings = found }
    }

    func close() {
        if isAccessing, let rootURL {
            rootURL.stopAccessingSecurityScopedResource()
            isAccessing = false
        }
    }

    private func resolveRoot() throws -> URL {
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
        tree?.titles[path] ?? Contents.displayName(FolderScanner.title(forFileName: (path as NSString).lastPathComponent))
    }

    /// The Library entry is a book on its own, or `path` is a chapter of a book in the folder:
    /// chapters are converted from the book, so they read as plain Markdown.
    func isInBook(_ path: String) -> Bool {
        (tree?.isBook ?? false) || path.split(separator: "/").dropLast().contains { FolderScanner.isBook(String($0)) }
    }

    /// The book `path` is a chapter of, as the book's own path in the folder: "" when the Library
    /// entry is itself the book, nil for a Markdown document.
    func bookPath(of path: String) -> String? {
        if tree?.isBook == true { return "" }
        let parts = path.split(separator: "/").map(String.init)
        guard let i = parts.dropLast().lastIndex(where: { FolderScanner.isBook($0) }) else { return nil }
        return parts[...i].joined(separator: "/")
    }

    /// What the reader page needs to know about the book a chapter belongs to (see `RenderPayload`).
    func book(of path: String) -> RenderPayload.Book? {
        guard let book = bookPath(of: path) else { return nil }
        let last = next(after: path).map { bookPath(of: $0) != book } ?? true
        return .init(title: book.isEmpty ? folder.displayTitle : title(for: book), last: last)
    }

    /// What the reader's slider runs along: the book, for a chapter; else everything in the folder, in
    /// reading order, so it agrees with the shelf. In a very large folder a touch would skip many
    /// documents, so there it is the open document alone.
    func span(of path: String) -> ReadingSpan {
        guard let book = bookPath(of: path) else {
            return documents.count > 200 ? ReadingSpan(paths: [path], lengths: [:]) : wholeSpan
        }
        if let known = spans[book] { return known }
        let span = ReadingSpan(paths: documents.filter { bookPath(of: $0) == book }, lengths: tree?.lengths ?? [:])
        spans[book] = span
        return span
    }

    private var wholeSpan: ReadingSpan {
        if let folderSpan { return folderSpan }
        let span = ReadingSpan(paths: documents, lengths: tree?.lengths ?? [:])
        folderSpan = span
        return span
    }

    /// How far through the whole Library entry a place is, books and all, for the shelf.
    func overallProgress(at path: String, progress: Double) -> Double? {
        wholeSpan.overall(at: path, progress: progress)
    }

    /// A book still in iCloud, listed as one document.
    func isUnopenedBook(_ path: String) -> Bool {
        tree?.unopenedBooks.contains(path) ?? false
    }

    /// Downloads a book that is still in iCloud and lists its chapters. Returns its first chapter,
    /// or the book itself when it can't be read (reading it then says why).
    func downloadBook(_ path: String) async -> String {
        guard let root = rootURL, let url = FolderAccess.file(atRelativePath: path, in: root) else { return path }
        _ = await Task.detached(priority: .userInitiated) { try? EpubCache.shared.outline(at: url) }.value
        await refresh()
        return documents.first { $0.hasPrefix(path + "/") } ?? path
    }

    /// Reads the start of each downloaded file for its front-matter title. Files still in iCloud are
    /// skipped rather than downloaded just for a title.
    func loadFrontMatterTitles() async {
        guard let root = rootURL else { return }
        let paths = documents
        let titles = await Task.detached(priority: .utility) { () -> [String: String] in
            var out: [String: String] = [:]
            for path in paths where FolderScanner.isMarkdown(path) {
                let url = root.appending(path: path)
                if let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
                   status != .current { continue }
                guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
                let data = (try? handle.read(upToCount: 16_384)) ?? Data()
                try? handle.close()
                let head = String(decoding: data, as: UTF8.self)
                guard let title = FrontMatter.summary(in: head)?.title?.trimmingCharacters(in: .whitespaces), !title.isEmpty else { continue }
                let fileTitle = FolderScanner.title(forFileName: (path as NSString).lastPathComponent)
                if title.caseInsensitiveCompare(fileTitle) != .orderedSame { out[path] = title }
            }
            return out
        }.value
        if titles != frontMatterTitles { frontMatterTitles = titles }
    }

    func read(_ path: String) async throws -> String {
        guard let root = rootURL else { throw FolderAccessError.missingBookmark }
        return try await Task.detached(priority: .userInitiated) { try DocumentSource.text(path, in: root) }.value
    }
}
