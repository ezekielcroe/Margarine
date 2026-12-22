import Foundation

/// One entry in a folder's tree. `id` is the path relative to the folder root.
nonisolated struct DocNode: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let isFolder: Bool
    var children: [DocNode]?
    /// The title to show when it isn't the file name: a book's title, a chapter's.
    var label: String? = nil
    /// A Markdown file's size in bytes.
    var length = 0

    var title: String { label ?? (isFolder ? name : FolderScanner.title(forFileName: name)) }
}

nonisolated struct FolderTree: Sendable {
    var nodes: [DocNode]
    /// Markdown documents in reading order (depth-first, natural sort).
    var documents: [String]
    /// Images and other non-Markdown files that documents may reference.
    var assets: [String]
    var hasObsidian: Bool
    /// Titles that aren't file names, by path: books and their chapters.
    var titles: [String: String] = [:]
    /// Each document's size in bytes, for how much of the whole it is (see `ReadingSpan`).
    var lengths: [String: Int] = [:]
    /// Books still in iCloud, listed as one document each until they are downloaded.
    var unopenedBooks: Set<String> = []
    /// The Library entry is an EPUB book, not a folder.
    var isBook = false
    /// What the Contents panel lists (see `Contents`).
    var contents: [ContentsNode] = []
    /// A book's authors, for a Library entry that is a book.
    var byline: String? = nil

    var allPaths: [String] { documents + assets }
}

/// Scans a folder (and its subfolders) for Markdown documents and EPUB books. Read-only. A book
/// shows as a folder of its chapters (see `EpubBook`).
nonisolated enum FolderScanner {
    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn"]
    static let assetExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "avif", "bmp", "tif", "tiff"]
    private static let skippedFolders: Set<String> = ["node_modules", "__pycache__"]
    private static let leadingNames: Set<String> = ["readme", "index", "_index", "home"]
    private static let maxDocuments = 10_000

    static func isMarkdown(_ name: String) -> Bool {
        markdownExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// What to read when `path` has gone from the folder: the next document after it in the old
    /// reading order that is still there, else the nearest one before it, else the first one left.
    static func replacement(for path: String, previousOrder: [String], remaining: [String]) -> String? {
        let present = Set(remaining)
        guard let index = previousOrder.firstIndex(of: path) else { return remaining.first }
        let after = previousOrder[(index + 1)...]
        let before = previousOrder[..<index].reversed()
        return after.first(where: present.contains) ?? before.first(where: present.contains) ?? remaining.first
    }

    static func title(forFileName name: String) -> String {
        isMarkdown(name) || isBook(name) ? (name as NSString).deletingPathExtension : name
    }

    static func isBook(_ name: String) -> Bool {
        (name as NSString).pathExtension.lowercased() == "epub"
    }

    /// `openingBooks: false` lists each book as a single document without reading it, for the shelf.
    static func scan(root: URL, openingBooks: Bool = true) -> FolderTree {
        if DocumentSource.isBookFile(root) { return scanBook(root) }
        let fm = FileManager.default
        var documents: [String] = []
        var assets: [String] = []
        var titles: [String: String] = [:]
        var lengths: [String: Int] = [:]
        var unopened: Set<String> = []
        var books: [String: EpubBook.Outline] = [:]

        /// A book as a folder of chapters; one still in iCloud, or one that can't be read, as a
        /// single document (reading it downloads the book, or says what is wrong).
        func book(_ url: URL, path: String) -> DocNode {
            let name = url.lastPathComponent
            let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
            if !openingBooks {
                // Listed below by its file name.
            } else if status == .notDownloaded {
                unopened.insert(path)
            } else if let outline = try? EpubCache.shared.outline(at: url) {
                titles[path] = outline.title
                books[path] = outline
                let chapters = outline.chapters.map { chapter -> DocNode in
                    let chapterPath = path + "/" + chapter.entry
                    documents.append(chapterPath)
                    titles[chapterPath] = chapter.title
                    lengths[chapterPath] = chapter.length
                    return DocNode(id: chapterPath, name: (chapter.entry as NSString).lastPathComponent, isFolder: false, label: chapter.title)
                }
                return DocNode(id: path, name: name, isFolder: true, children: chapters, label: outline.title)
            }
            documents.append(path)
            return DocNode(id: path, name: name, isFolder: false)
        }

        func rank(_ name: String) -> Int {
            leadingNames.contains((name as NSString).deletingPathExtension.lowercased()) ? 0 : 1
        }

        func walk(_ url: URL, rel: String, depth: Int) -> [DocNode] {
            guard depth < 16, documents.count < maxDocuments,
                  let items = try? fm.contentsOfDirectory(
                      at: url, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                      options: [.skipsHiddenFiles, .skipsPackageDescendants])
            else { return [] }

            let sorted = items.sorted { a, b in
                let ra = rank(a.lastPathComponent), rb = rank(b.lastPathComponent)
                if ra != rb { return ra < rb }
                return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
            }

            var nodes: [DocNode] = []
            for item in sorted {
                let name = item.lastPathComponent
                let path = rel.isEmpty ? name : "\(rel)/\(name)"
                let isDirectory = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDirectory {
                    if skippedFolders.contains(name.lowercased()) { continue }
                    let children = walk(item, rel: path, depth: depth + 1)
                    if !children.isEmpty {
                        nodes.append(DocNode(id: path, name: name, isFolder: true, children: children))
                    }
                } else if isMarkdown(name) {
                    documents.append(path)
                    let length = (try? item.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
                    lengths[path] = length
                    nodes.append(DocNode(id: path, name: name, isFolder: false, children: nil, length: length ?? 0))
                } else if isBook(name) {
                    nodes.append(book(item, path: path))
                } else if assetExtensions.contains((name as NSString).pathExtension.lowercased()) {
                    assets.append(path)
                }
            }
            return nodes
        }

        let nodes = walk(root, rel: "", depth: 0)
        let hasObsidian = fm.fileExists(atPath: root.appending(path: ".obsidian").path(percentEncoded: false))
        return FolderTree(nodes: nodes, documents: documents, assets: assets, hasObsidian: hasObsidian,
                          titles: titles, lengths: lengths, unopenedBooks: unopened,
                          contents: Contents.build(nodes: nodes, books: books, isBook: false))
    }

    /// A Library entry that is a book: its chapters, at their archive paths.
    private static func scanBook(_ url: URL) -> FolderTree {
        let name = url.lastPathComponent
        guard let outline = try? EpubCache.shared.outline(at: url) else {
            let node = DocNode(id: name, name: name, isFolder: false)
            return FolderTree(nodes: [node], documents: [name], assets: [], hasObsidian: false, isBook: true,
                              contents: Contents.build(nodes: [node], books: [:], isBook: false))
        }
        var titles: [String: String] = [:]
        let nodes = outline.chapters.map { chapter -> DocNode in
            titles[chapter.entry] = chapter.title
            return DocNode(id: chapter.entry, name: (chapter.entry as NSString).lastPathComponent, isFolder: false, label: chapter.title)
        }
        return FolderTree(nodes: nodes, documents: outline.chapters.map(\.entry), assets: [], hasObsidian: false,
                          titles: titles,
                          lengths: Dictionary(outline.chapters.map { ($0.entry, $0.length) }, uniquingKeysWith: { a, _ in a }),
                          isBook: true,
                          contents: Contents.build(nodes: nodes, books: ["": outline], isBook: true),
                          byline: outline.authors.isEmpty ? nil : ListFormatter.localizedString(byJoining: outline.authors))
    }
}

/// Reads files with file coordination, which also pulls down iCloud files that aren't local yet.
nonisolated enum DocumentLoader {
    static func readData(at url: URL) throws -> Data {
        var coordinationError: NSError?
        var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { readURL in
            result = Result { try Data(contentsOf: readURL) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    static func readText(at url: URL) throws -> String {
        decodeText(try readData(at: url))
    }

    /// UTF-8 (nearly every Markdown file), UTF-16 when the bytes say so, else Windows-1252, the usual
    /// encoding of older Western text files (a superset of Latin-1).
    static func decodeText(_ data: Data) -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let text = String(data: data, encoding: .utf16) { return text }
        if let text = String(data: data, encoding: .utf8) { return text }
        // UTF-16 without a byte-order mark: text in 8-bit encodings never contains zero bytes.
        if data.contains(0) {
            let bytes = Array(data)
            let zerosAtOdd = stride(from: 1, to: bytes.count, by: 2).filter { bytes[$0] == 0 }.count
            let zerosAtEven = stride(from: 0, to: bytes.count, by: 2).filter { bytes[$0] == 0 }.count
            if let text = String(data: data, encoding: zerosAtOdd >= zerosAtEven ? .utf16LittleEndian : .utf16BigEndian) {
                return text
            }
        }
        if let text = String(data: data, encoding: .windowsCP1252) { return text }
        return String(decoding: data, as: UTF8.self)
    }
}
