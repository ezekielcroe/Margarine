import Foundation

/// One thing standing on a folder's shelf.
nonisolated struct ShelfItem: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// A Markdown file, as a spine.
        case document
        /// An EPUB in the folder, cover outwards.
        case book
        /// A card naming the subfolder that what follows it is in.
        case divider
    }

    /// The path in the folder. A divider's ends in "/", so it can't be a file's.
    var id: String
    var title: String
    var kind: Kind
    /// Size in bytes, for how thick a spine is.
    var length: Int = 0
    /// It follows a subfolder it isn't part of, so it stands a little apart.
    var isApart = false
}

/// What stands on a folder's shelf, in reading order. Kept on disk, so the Library can draw its
/// shelves before it has looked in the folders again.
nonisolated struct ShelfList: Codable, Equatable, Sendable {
    var items: [ShelfItem] = []
    var documents = 0
    var books = 0
    /// Documents and books past the limit, which aren't on the shelf.
    var left = 0

    /// Plenty to scroll along; anything longer is easier to find in Contents.
    static let limit = 2_000

    init(nodes: [DocNode], limit: Int = ShelfList.limit) {
        var apart = false
        func add(_ item: ShelfItem) {
            if item.kind != .divider, documents + books > limit { left += 1; return }
            var item = item
            item.isApart = apart && item.kind != .divider
            apart = false
            items.append(item)
        }
        func walk(_ nodes: [DocNode]) {
            for node in nodes {
                if FolderScanner.isBook(node.name) {
                    books += 1
                    // By file name: the book's own title comes with its cover.
                    add(ShelfItem(id: node.id, title: Self.title(node.name), kind: .book))
                } else if node.isFolder {
                    let children = node.children ?? []
                    if documents + books < limit, children.contains(where: { !$0.isFolder || FolderScanner.isBook($0.name) }) {
                        add(ShelfItem(id: node.id + "/", title: Contents.displayName(node.name), kind: .divider))
                    }
                    walk(children)
                    apart = true
                } else {
                    documents += 1
                    add(ShelfItem(id: node.id, title: Self.title(node.name), kind: .document, length: node.length))
                }
            }
        }
        walk(nodes)
    }

    private static func title(_ name: String) -> String {
        Contents.displayName(FolderScanner.title(forFileName: name))
    }

    /// The item `path` is, or the book it is a chapter of.
    func item(holding path: String) -> ShelfItem? {
        items.first { $0.id == path || ($0.kind == .book && path.hasPrefix($0.id + "/")) }
    }

    /// "7 documents, 1 book".
    var summary: String {
        var parts: [String] = []
        if documents > 0 { parts.append(documents == 1 ? "1 document" : "\(documents.formatted()) documents") }
        if books > 0 { parts.append(books == 1 ? "1 book" : "\(books.formatted()) books") }
        return parts.isEmpty ? "Empty" : parts.joined(separator: ", ")
    }
}

/// How big a document's spine is, at the usual text size. It goes with the title and the length
/// alone, so a document looks the same every time.
nonisolated struct SpineSize: Equatable, Sendable {
    var width: Double
    var height: Double
    /// Lines the title may take.
    var lines: Int

    static let tallest = 142.0

    init(title: String, length: Int) {
        let thickness = 17 + Double(max(length, 0)).squareRoot() * 0.26
        // A long title needs room for a second line, however short the document.
        width = min(50, max(title.count > 17 ? 37 : 25, thickness)).rounded()
        lines = width >= 37 ? 2 : 1
        height = max(lines == 2 ? 130 : 118, 118 + Double(StableHash.of(title) % 25))
    }
}

/// FNV-1a: Swift's own hash changes on every launch, and a book must keep its look.
nonisolated enum StableHash {
    static func of(_ text: String) -> UInt64 {
        text.utf8.reduce(UInt64(0xCBF2_9CE4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
    }
}
