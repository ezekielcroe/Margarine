import Foundation

/// An EPUB book: a ZIP archive holding a package file (OPF) that lists the chapters (XHTML) in
/// reading order, plus a table of contents. Margarine reads each chapter as a document: the chapter
/// is converted to Markdown (`EpubMarkdown`) and its images are served from the archive.
///
/// Inside a folder, the book `Books/Novel.epub` shows as a folder of chapters whose paths are
/// `Books/Novel.epub/<path of the chapter in the archive>`, so the reader's relative links and
/// images resolve the way they do between files. A Library entry that is a book on its own uses the
/// archive paths as they are.
nonisolated struct EpubBook: Sendable {
    struct Chapter: Sendable, Equatable {
        /// The chapter's path in the archive ("OEBPS/text/ch01.xhtml").
        var entry: String
        var title: String
        /// The size of the chapter's file, for how much of the book it is (see `ReadingSpan`).
        var length = 0
    }

    /// One entry of the book's own table of contents: a place in a chapter file, with the entries
    /// nested under it (a part's chapters, a chapter's sections).
    struct TOCEntry: Sendable, Equatable {
        var title: String
        /// The chapter file's path in the archive; always one of `Outline.chapters`.
        var entry: String
        /// The id within the file the entry points to, if any.
        var fragment: String?
        var children: [TOCEntry] = []
        /// False for a heading with no link of its own (a part's title), which leads to its first child.
        var hasOwnLink = true
    }

    struct Outline: Sendable {
        var title: String
        var authors: [String]
        var language: String?
        /// In reading order: the spine's main sequence, then its other parts (notes, answers).
        var chapters: [Chapter]
        /// The table of contents as the publisher wrote it, nesting and anchors kept. Empty when the
        /// book has none, or none that points at its chapters.
        var toc: [TOCEntry] = []
        /// The cover picture's path in the archive, when the book has one that can be drawn.
        var cover: String?

        static let untitled = "Untitled Book"
        /// The title the book gives itself, or nil when it gives none.
        var ownTitle: String? { title == Self.untitled ? nil : title }
    }

    enum EpubError: LocalizedError, Equatable {
        case drm, noPackage, noChapters

        var errorDescription: String? {
            switch self {
            case .drm: "This book is copy-protected (DRM), which Margarine can’t read."
            case .noPackage: "This file isn’t an EPUB book, or it is damaged."
            case .noChapters: "This book has no pages Margarine can show."
            }
        }
    }

    let zip: ZipArchive
    let outline: Outline

    init(data: Data) throws {
        let zip: ZipArchive
        do {
            zip = try ZipArchive(data: data)
        } catch ZipArchive.ZipError.notAZip {
            throw EpubError.noPackage
        }
        self.zip = zip
        if let encryption = zip.entry("META-INF/encryption.xml"),
           Self.isProtected(try zip.readText(encryption.path)) {
            throw EpubError.drm
        }
        guard let packagePath = Self.packagePath(in: zip) else { throw EpubError.noPackage }
        let package = HTMLTree.parse(try zip.readText(packagePath))
        let packageDir = Self.directory(of: packagePath)

        // Metadata.
        let metadata = package.first(named: "metadata") ?? package
        let title = metadata.first(named: "title")?.flatText ?? ""
        let creators = metadata.all(named: "creator")
        let authors = creators.filter { ($0.attr("opf:role") ?? "aut") == "aut" }
        let names = (authors.isEmpty ? creators : authors).map(\.flatText).filter { !$0.isEmpty }
        let language = metadata.first(named: "language")?.flatText

        // Manifest: id → (archive path, media type, properties).
        struct Item { var path: String; var mediaType: String; var properties: [String] }
        var manifest: [String: Item] = [:]
        for item in package.all(named: "item") {
            guard let id = item.attr("id"), let href = item.attr("href") else { continue }
            let resolved = Self.resolve(Self.stripFragment(href), from: packageDir)
            let path = zip.entry(resolved)?.path ?? resolved
            manifest[id] = Item(path: path, mediaType: (item.attr("media-type") ?? "").lowercased(),
                                properties: (item.attr("properties") ?? "").split(separator: " ").map(String.init))
        }

        // The cover, as EPUB 3 marks it, then EPUB 2, then a picture named like one.
        func picture(_ item: Item?) -> String? {
            guard let item else { return nil }
            if Self.isPicture(item.path, mediaType: item.mediaType) { return zip.contains(item.path) ? item.path : nil }
            return Self.isChapter(item.path, mediaType: item.mediaType) ? Self.firstPicture(in: item.path, zip: zip) : nil
        }
        let coverID = metadata.all(named: "meta").first { $0.attr("name")?.lowercased() == "cover" }?.attr("content")
        let coverPage = package.first(named: "guide")?.all(named: "reference")
            .first { $0.attr("type")?.lowercased() == "cover" }?.attr("href")
            .map { Self.resolve(Self.stripFragment($0), from: packageDir) }
        let cover = picture(manifest.values.first { $0.properties.contains("cover-image") })
            ?? picture(coverID.flatMap { manifest[$0] })
            ?? coverPage.flatMap { zip.contains($0) ? Self.firstPicture(in: $0, zip: zip) : nil }
            ?? manifest.sorted { $0.key < $1.key }.first { id, item in
                Self.isPicture(item.path, mediaType: item.mediaType) && zip.contains(item.path)
                    && (id.lowercased().contains("cover") || (item.path as NSString).lastPathComponent.lowercased().contains("cover"))
            }?.value.path

        // Spine: the reading order.
        let spine = package.first(named: "spine")
        var main: [String] = []
        var extra: [String] = []
        var seen: Set<String> = []
        for ref in spine?.all(named: "itemref") ?? [] {
            guard let id = ref.attr("idref"), let item = manifest[id], Self.isChapter(item.path, mediaType: item.mediaType),
                  zip.contains(item.path), seen.insert(item.path).inserted else { continue }
            if ref.attr("linear")?.lowercased() == "no" { extra.append(item.path) } else { main.append(item.path) }
        }
        let order = main + extra
        guard !order.isEmpty else { throw EpubError.noChapters }

        // The table of contents: EPUB 3's nav document, else EPUB 2's NCX. Entries that point
        // outside the spine are dropped (a group with no link of its own goes where its first child goes).
        let spineSet = Set(order)
        let target: (String, String) -> (entry: String, fragment: String?)? = { href, base in
            guard !Self.hasScheme(href) else { return nil }
            let resolved = Self.resolve(Self.stripFragment(href), from: base)
            let path = zip.entry(resolved)?.path ?? resolved
            guard spineSet.contains(path) else { return nil }
            let fragment = href.firstIndex(of: "#").map { String(href[href.index(after: $0)...]) }
            return (path, fragment.flatMap { $0.isEmpty ? nil : ($0.removingPercentEncoding ?? $0) })
        }
        var toc: [TOCEntry] = []
        if let nav = manifest.values.first(where: { $0.properties.contains("nav") }),
           let text = try? zip.readText(nav.path) {
            let doc = HTMLTree.parse(text)
            let navs = doc.all(named: "nav")
            let tocNav = navs.first { $0.epubTypes.contains("toc") || $0.roles.contains("doc-toc") } ?? navs.first
            if let list = tocNav?.first(named: "ol") {
                toc = Self.navEntries(list, base: Self.directory(of: nav.path), target: target)
            }
        }
        if toc.isEmpty {
            let ncx = spine?.attr("toc").flatMap { manifest[$0] }
                ?? manifest.values.first(where: { $0.mediaType == "application/x-dtbncx+xml" })
            if let ncx, let text = try? zip.readText(ncx.path), let map = HTMLTree.parse(text).first(named: "navmap") {
                toc = Self.ncxEntries(map, base: Self.directory(of: ncx.path), target: target)
            }
        }

        // Each file's title is the first contents entry that points into it.
        var titles: [String: String] = [:]
        func collectTitles(_ entries: [TOCEntry]) {
            for entry in entries {
                // A part borrows its first chapter's place, not its name: the chapter names the file.
                if !entry.hasOwnLink { collectTitles(entry.children) }
                if titles[entry.entry] == nil { titles[entry.entry] = entry.title }
                if entry.hasOwnLink { collectTitles(entry.children) }
            }
        }
        collectTitles(toc)

        var chapters: [Chapter] = []
        for (index, path) in order.enumerated() {
            let title = titles[path]
                ?? Self.fallbackTitle(path: path, zip: zip, bookTitle: title, previous: chapters.last?.title, index: index)
            chapters.append(Chapter(entry: path, title: title, length: zip.entry(path)?.size ?? 0))
        }
        outline = Outline(title: title.isEmpty ? Outline.untitled : title, authors: names,
                          language: language, chapters: chapters, toc: toc, cover: cover)
    }

    /// An EPUB 3 nav list: `<ol><li><a href>Title</a><ol>…</ol></li>…</ol>`. A `<span>` heading
    /// with no link (a part's title, say) leads to its first child.
    static func navEntries(_ list: HTMLNode, base: String,
                           target: (String, String) -> (entry: String, fragment: String?)?) -> [TOCEntry] {
        var out: [TOCEntry] = []
        for item in list.elements where item.localName == "li" {
            /// Inside a nested list of this item: a child entry's label, not this one's.
            func isNested(_ node: HTMLNode) -> Bool {
                var parent = node.parent
                while let p = parent, p !== item {
                    if p.localName == "ol" { return true }
                    parent = p.parent
                }
                return false
            }
            let label = item.elements.first { $0.localName == "a" || $0.localName == "span" }
                ?? item.first { ($0.localName == "a" || $0.localName == "span") && !isNested($0) }
            let children = item.elements.first { $0.localName == "ol" }.map { navEntries($0, base: base, target: target) } ?? []
            let title = label.map { Self.cleanLabel($0.flatText) } ?? ""
            if let entry = makeEntry(title: title, href: label?.attr("href"), base: base, children: children, target: target) {
                out.append(entry)
            } else {
                out += children // a heading that leads nowhere: its children move up a level
            }
        }
        return out
    }

    /// An EPUB 2 NCX `<navMap>`: nested `<navPoint>`s, each with a `<navLabel>` and a `<content src>`.
    static func ncxEntries(_ parent: HTMLNode, base: String,
                           target: (String, String) -> (entry: String, fragment: String?)?) -> [TOCEntry] {
        var out: [TOCEntry] = []
        for point in parent.elements where point.localName == "navpoint" {
            let children = ncxEntries(point, base: base, target: target)
            let title = Self.cleanLabel(point.elements.first { $0.localName == "navlabel" }?.flatText ?? "")
            let src = point.elements.first { $0.localName == "content" }?.attr("src")
            if let entry = makeEntry(title: title, href: src, base: base, children: children, target: target) {
                out.append(entry)
            } else {
                out += children
            }
        }
        return out
    }

    private static func makeEntry(title: String, href: String?, base: String, children: [TOCEntry],
                                  target: (String, String) -> (entry: String, fragment: String?)?) -> TOCEntry? {
        guard !title.isEmpty else { return nil }
        if let href, let place = target(href, base) {
            return TOCEntry(title: title, entry: place.entry, fragment: place.fragment, children: children)
        }
        guard let first = children.first else { return nil }
        return TOCEntry(title: title, entry: first.entry, fragment: first.fragment, children: children, hasOwnLink: false)
    }

    /// Contents labels as shown: runs of whitespace (line breaks in the source) become one space.
    static func cleanLabel(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Every entry of the contents, depth first.
    var tocEntries: [TOCEntry] {
        var out: [TOCEntry] = []
        func walk(_ entries: [TOCEntry]) {
            for entry in entries {
                out.append(entry)
                walk(entry.children)
            }
        }
        walk(outline.toc)
        return out
    }

    // MARK: Helpers

    /// Encryption that only obscures embedded fonts is not DRM: the text is readable.
    static func isProtected(_ encryptionXML: String) -> Bool {
        let fontObfuscation: Set<String> = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#rc"]
        let doc = HTMLTree.parse(encryptionXML)
        let encrypted = doc.all(named: "encrypteddata")
        guard !encrypted.isEmpty else { return false }
        return encrypted.contains { data in
            guard let algorithm = data.first(named: "encryptionmethod")?.attr("algorithm") else { return true }
            return !fontObfuscation.contains(algorithm.lowercased())
        }
    }

    /// The package file named by META-INF/container.xml, else the first .opf in the archive.
    static func packagePath(in zip: ZipArchive) -> String? {
        if let text = try? zip.readText("META-INF/container.xml") {
            let rootfiles = HTMLTree.parse(text).all(named: "rootfile")
            let preferred = rootfiles.first { ($0.attr("media-type") ?? "").lowercased() == "application/oebps-package+xml" } ?? rootfiles.first
            if let path = preferred?.attr("full-path"), let entry = zip.entry(path.removingPercentEncoding ?? path) {
                return entry.path
            }
        }
        return zip.paths.first { $0.lowercased().hasSuffix(".opf") }
    }

    static func isChapter(_ path: String, mediaType: String) -> Bool {
        if mediaType == "application/xhtml+xml" || mediaType == "text/html" { return true }
        if !mediaType.isEmpty { return false }
        return ["xhtml", "html", "htm"].contains((path as NSString).pathExtension.lowercased())
    }

    /// A picture Margarine can draw as a cover. SVG is left out: a cover is decoded as a bitmap.
    static func isPicture(_ path: String, mediaType: String) -> Bool {
        if mediaType.contains("svg") { return false }
        if !mediaType.isEmpty { return mediaType.hasPrefix("image/") }
        return ["jpg", "jpeg", "png", "gif", "webp"].contains((path as NSString).pathExtension.lowercased())
    }

    /// The first picture on a page: a cover page holds an `<img>`, or an SVG `<image>` around one.
    private static func firstPicture(in page: String, zip: ZipArchive) -> String? {
        guard let text = try? zip.readText(page),
              let node = HTMLTree.parse(text).first(where: { $0.localName == "img" || $0.localName == "image" }),
              let href = node.attr("src") ?? node.attr("xlink:href") ?? node.attr("href"), !hasScheme(href) else { return nil }
        let path = resolve(stripFragment(href), from: directory(of: page))
        return isPicture(path, mediaType: "") ? zip.entry(path)?.path : nil
    }

    /// A chapter the contents don't name: its first heading, else its <title>, else "Cover" for a
    /// cover page, else the chapter before it continued (books split long chapters into files).
    private static func fallbackTitle(path: String, zip: ZipArchive, bookTitle: String, previous: String?, index: Int) -> String {
        if let text = try? zip.readText(path) {
            let doc = HTMLTree.parse(text)
            if let heading = doc.first(where: { ["h1", "h2", "h3"].contains($0.localName) })?.flatText, !heading.isEmpty {
                return heading
            }
            if let title = doc.first(named: "title")?.flatText, !title.isEmpty,
               title.caseInsensitiveCompare(bookTitle) != .orderedSame {
                return title
            }
        }
        if (path as NSString).lastPathComponent.lowercased().contains("cover") { return "Cover" }
        if let previous { return previous.hasSuffix(" (continued)") ? previous : previous + " (continued)" }
        return "Section \(index + 1)"
    }

    static func directory(of path: String) -> String {
        path.split(separator: "/").dropLast().joined(separator: "/")
    }

    static func stripFragment(_ href: String) -> String {
        String(href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }

    static func hasScheme(_ href: String) -> Bool {
        href.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) != nil
    }

    /// An href inside the archive (percent-encoded, relative to `dir`) as an archive path.
    static func resolve(_ href: String, from dir: String) -> String {
        let decoded = href.removingPercentEncoding ?? href
        var parts = decoded.hasPrefix("/") ? [] : dir.split(separator: "/").map(String.init)
        for segment in decoded.split(separator: "/") {
            switch segment {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(String(segment))
            }
        }
        return parts.joined(separator: "/")
    }

    /// Every place a link in the book points to, as "archive path#id". Only these ids get an
    /// anchor in the Markdown, so the chapters aren't strewn with the ids books put on every line.
    func linkTargets() -> Set<String> {
        // The contents' anchors too: the Contents panel goes to them.
        var out = Set(tocEntries.compactMap { entry in entry.fragment.map { entry.entry + "#" + $0 } })
        guard let pattern = try? NSRegularExpression(pattern: #"href\s*=\s*["']([^"']*#[^"']+)["']"#) else { return out }
        for chapter in outline.chapters {
            guard let text = try? zip.readText(chapter.entry) else { continue }
            let ns = text as NSString
            let dir = Self.directory(of: chapter.entry)
            for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let href = HTMLTree.decodeEntities(ns.substring(with: match.range(at: 1)))
                guard !Self.hasScheme(href), let hash = href.firstIndex(of: "#") else { continue }
                let pathPart = String(href[..<hash])
                let fragment = String(href[href.index(after: hash)...])
                let path = pathPart.isEmpty ? chapter.entry : (zip.entry(Self.resolve(pathPart, from: dir))?.path ?? Self.resolve(pathPart, from: dir))
                out.insert(path + "#" + (fragment.removingPercentEncoding ?? fragment))
            }
        }
        return out
    }
}

/// Books opened recently, so turning chapters and loading their images doesn't unzip the book again,
/// and the outlines of every book seen, so rescanning a folder doesn't read its books again.
nonisolated final class EpubCache: @unchecked Sendable {
    static let shared = EpubCache()

    private struct Key: Hashable {
        var path: String
        var modified: Date?
        var size: Int?
    }

    private final class Loaded {
        let key: Key
        let book: EpubBook
        var targets: Set<String>?
        var markdown: [String: String] = [:]
        init(key: Key, book: EpubBook) { self.key = key; self.book = book }
    }

    private enum Known {
        case outline(EpubBook.Outline)
        case failed(Error)
    }

    private let lock = NSLock()
    private var loaded: [Loaded] = [] // most recently used last
    private var known: [Key: Known] = [:]
    private let keep = 3

    private func key(for url: URL) -> Key {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return Key(path: url.standardizedFileURL.path(percentEncoded: false), modified: values?.contentModificationDate, size: values?.fileSize)
    }

    private func load(_ url: URL) throws -> Loaded {
        let key = key(for: url)
        if let hit: Loaded = lock.withLock({
            guard let index = loaded.firstIndex(where: { $0.key == key }) else { return nil }
            let hit = loaded.remove(at: index)
            loaded.append(hit)
            return hit
        }) { return hit }

        let book: EpubBook
        do {
            book = try EpubBook(data: DocumentLoader.readData(at: url))
        } catch let error as EpubBook.EpubError {
            remember(.failed(error), for: key)
            throw error
        } catch let error as ZipArchive.ZipError {
            remember(.failed(error), for: key)
            throw error
        }
        let fresh = Loaded(key: key, book: book)
        lock.withLock {
            loaded.removeAll { $0.key.path == key.path }
            loaded.append(fresh)
            if loaded.count > keep { loaded.removeFirst(loaded.count - keep) }
        }
        remember(.outline(book.outline), for: key)
        return fresh
    }

    /// One entry per book: an older version of the file is forgotten.
    private func remember(_ value: Known, for key: Key) {
        lock.withLock {
            known = known.filter { $0.key.path != key.path }
            known[key] = value
        }
    }

    func book(at url: URL) throws -> EpubBook { try load(url).book }

    /// The book's title and chapters. A book that couldn't be read fails again without being reread
    /// until the file changes.
    func outline(at url: URL) throws -> EpubBook.Outline {
        let key = key(for: url)
        switch lock.withLock({ known[key] }) {
        case .outline(let outline): return outline
        case .failed(let error): throw error
        case nil: return try load(url).book.outline
        }
    }

    /// The chapter at `entry` as Markdown.
    func markdown(for entry: String, in url: URL) throws -> String {
        let book = try load(url)
        if let done = lock.withLock({ book.markdown[entry] }) { return done }
        let targets: Set<String>
        if let known = lock.withLock({ book.targets }) {
            targets = known
        } else {
            targets = book.book.linkTargets()
            lock.withLock { book.targets = targets }
        }
        let path = book.book.zip.entry(entry)?.path ?? entry
        let source = try book.book.zip.readText(path)
        let prefix = path + "#"
        let ids = Set(targets.compactMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil })
        let markdown = EpubMarkdown.convert(source, entry: path, targets: ids)
        lock.withLock { book.markdown[entry] = markdown }
        return markdown
    }

    /// A file in the book (an image, usually).
    func data(for entry: String, in url: URL) throws -> Data {
        try load(url).book.zip.read(entry)
    }
}

/// Where a document path of an open folder leads: a file, a chapter of a book, or a book that isn't
/// listed as chapters (still in iCloud, copy-protected or damaged).
nonisolated enum DocumentSource {
    enum Location: Equatable, Sendable {
        case file(URL)
        case chapter(book: URL, entry: String)
        case book(URL)
    }

    static func isBookFile(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "epub" else { return false }
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? url.hasDirectoryPath
        return !isDirectory
    }

    /// `root` is the Library entry: a folder, or a book on its own.
    static func locate(_ path: String, in root: URL) -> Location? {
        let relative = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if isBookFile(root) {
            if relative.isEmpty || relative == root.lastPathComponent { return .book(root) }
            return .chapter(book: root, entry: relative)
        }
        guard let url = FolderAccess.file(atRelativePath: relative, in: root) else { return nil }
        let parts = relative.split(separator: "/").map(String.init)
        for index in parts.indices where parts[index].lowercased().hasSuffix(".epub") {
            guard let book = FolderAccess.file(atRelativePath: parts[...index].joined(separator: "/"), in: root),
                  isBookFile(book) else { continue }
            if index == parts.count - 1 { return .book(book) }
            return .chapter(book: book, entry: parts[(index + 1)...].joined(separator: "/"))
        }
        return .file(url)
    }

    /// The file on disk behind a path, for iCloud download checks.
    static func backingFile(_ path: String, in root: URL) -> URL? {
        switch locate(path, in: root) {
        case .file(let url), .book(let url), .chapter(let url, _): url
        case nil: nil
        }
    }

    /// A document's Markdown.
    static func text(_ path: String, in root: URL) throws -> String {
        switch locate(path, in: root) {
        case .file(let url):
            return try DocumentLoader.readText(at: url)
        case .chapter(let book, let entry):
            return try EpubCache.shared.markdown(for: entry, in: book)
        case .book(let url):
            let name = FolderScanner.title(forFileName: url.lastPathComponent)
            do {
                let outline = try EpubCache.shared.outline(at: url)
                return "# \(EpubMarkdown.escapeHeading(outline.title))\n\nThis book has downloaded. Close it and open it again from your Library to read it.\n"
            } catch {
                return problem(name: name, error: error)
            }
        case nil:
            throw CocoaError(.fileNoSuchFile)
        }
    }

    /// A file a page loads (`margarine://folder/<path>`): from the folder, or from inside a book.
    static func data(_ path: String, in root: URL) throws -> Data {
        switch locate(path, in: root) {
        case .file(let url): try DocumentLoader.readData(at: url)
        case .chapter(let book, let entry): try EpubCache.shared.data(for: entry, in: book)
        case .book, nil: throw CocoaError(.fileNoSuchFile)
        }
    }

    /// The page shown for a book Margarine can't open.
    static func problem(name: String, error: Error) -> String {
        let reason = switch error {
        case EpubBook.EpubError.drm:
            "It is copy-protected (DRM). Books from some stores can only be read in that store’s app; DRM-free books, such as those from Standard Ebooks or Project Gutenberg, open here."
        case EpubBook.EpubError.noPackage, ZipArchive.ZipError.notAZip, ZipArchive.ZipError.damaged:
            "The file seems to be damaged, or it isn’t an EPUB book."
        case EpubBook.EpubError.noChapters:
            "It has no pages Margarine can show."
        default:
            error.localizedDescription
        }
        return "# \(EpubMarkdown.escapeHeading(name))\n\nMargarine can’t open this book. \(EpubMarkdown.escapeText(reason))\n"
    }
}
