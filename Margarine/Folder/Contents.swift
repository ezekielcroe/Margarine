import Foundation

/// One row of the Contents panel: a part (a subfolder), a book in the folder, a chapter (a Markdown
/// file, or an entry of a book's own contents) or a section (a heading, or a nested book entry).
///
/// The reader still reads files ("documents"); this is how they are presented. A book shows its
/// publisher's table of contents, so a chapter split across several files is one entry, and a file
/// holding several chapters gives several.
nonisolated struct ContentsNode: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable { case part, book, chapter, section }

    var id: String
    var title: String
    var kind: Kind
    /// The document it opens; nil for a part or a book, which only group what is under them.
    var path: String?
    /// An anchor in a book's chapter file.
    var fragment: String? = nil
    /// A heading's 0-based source line in a Markdown file.
    var line: Int? = nil
    var children: [ContentsNode] = []
}

nonisolated enum Contents {
    /// The whole folder: subfolders as parts, Markdown files as chapters, books as their contents.
    /// `books` holds the outline of every book that could be read, by its path ("" for a Library
    /// entry that is a book on its own).
    static func build(nodes: [DocNode], books: [String: EpubBook.Outline], isBook: Bool) -> [ContentsNode] {
        if isBook, let outline = books[""] { return book(outline, prefix: "") }
        func convert(_ node: DocNode) -> ContentsNode? {
            if FolderScanner.isBook(node.name), node.isFolder, let outline = books[node.id] {
                return ContentsNode(id: node.id, title: node.title, kind: .book, path: nil,
                                    children: book(outline, prefix: node.id + "/"))
            }
            // File and folder names lose the numbers that only put them in order.
            let title = node.label ?? displayName(node.title)
            if node.isFolder {
                let children = (node.children ?? []).compactMap(convert)
                return children.isEmpty ? nil : ContentsNode(id: node.id, title: title, kind: .part, path: nil, children: children)
            }
            return ContentsNode(id: node.id, title: title, kind: .chapter, path: node.id)
        }
        return nodes.compactMap(convert)
    }

    /// "01 Setup", "2. Setup", "03_Setup" and "04 - Setup" read as "Setup". A name that is only a
    /// number ("2024") or a number and a word joined to it ("3D models") stays as it is.
    static func displayName(_ name: String) -> String {
        guard let match = name.range(of: #"^\d{1,4}\s*[._\-–—)]?\s+|^\d{1,4}[._\-–—)]\s*"#, options: .regularExpression)
        else { return name }
        let rest = name[match.upperBound...]
        return rest.isEmpty ? name : String(rest)
    }

    /// A book's contents. Its chapter files are documents at `prefix + archive path`. With no usable
    /// table of contents, each file is a chapter, as before.
    static func book(_ outline: EpubBook.Outline, prefix: String) -> [ContentsNode] {
        guard !outline.toc.isEmpty else {
            return outline.chapters.map {
                ContentsNode(id: prefix + $0.entry, title: $0.title, kind: .chapter, path: prefix + $0.entry)
            }
        }
        var serial = 0
        var listed: Set<String> = []
        func convert(_ entries: [EpubBook.TOCEntry], depth: Int) -> [ContentsNode] {
            entries.map { entry in
                serial += 1
                listed.insert(entry.entry)
                let path = prefix + entry.entry
                return ContentsNode(id: "\(path)#\(entry.fragment ?? "")~\(serial)", title: entry.title,
                                    kind: depth == 0 ? .chapter : .section, path: path, fragment: entry.fragment,
                                    children: convert(entry.children, depth: depth + 1))
            }
        }
        var nodes = convert(outline.toc, depth: 0)
        // Books often leave the cover and title page out of their contents: one entry keeps the
        // start of the book in reach.
        if let first = outline.chapters.first, !listed.contains(first.entry) {
            nodes.insert(ContentsNode(id: prefix + first.entry + "#~start", title: first.title, kind: .chapter,
                                      path: prefix + first.entry), at: 0)
        }
        return nodes
    }

    /// A Markdown file's headings as sections under it. A lone top-level heading at the start is the
    /// file's title, already the chapter's name, so it is left out. Two levels are shown, the second
    /// nested under the first.
    static func sections(_ headings: [MarkdownOutline.Heading], path: String) -> [ContentsNode] {
        var list = headings
        if let first = list.first, let top = list.map(\.level).min(), first.level == top,
           list.filter({ $0.level == top }).count == 1 {
            list.removeFirst()
        }
        guard let top = list.map(\.level).min() else { return [] }
        var out: [ContentsNode] = []
        for heading in list where heading.level <= top + 1 {
            let node = ContentsNode(id: "\(path)#L\(heading.line)", title: heading.text, kind: .section,
                                    path: path, line: heading.line)
            if heading.level == top || out.isEmpty {
                out.append(node)
            } else {
                out[out.count - 1].children.append(node)
            }
        }
        return out
    }

    /// Every node, depth first.
    static func flatten(_ nodes: [ContentsNode]) -> [ContentsNode] {
        nodes.flatMap { [$0] + flatten($0.children) }
    }

    /// The ids from the top of the tree down to `id`, itself included; empty if it isn't there.
    static func lineage(of id: String, in nodes: [ContentsNode]) -> [String] {
        for node in nodes {
            if node.id == id { return [id] }
            let below = lineage(of: id, in: node.children)
            if !below.isEmpty { return [node.id] + below }
        }
        return []
    }

    /// The entry the reader is in. Among the entries for the open document, the one named like the
    /// heading being read (`heading`), else the first. A file the contents don't list (the rest of a
    /// chapter split across files) belongs to the last entry before it in reading order.
    static func currentID(in nodes: [ContentsNode], documents: [String], path: String, heading: String?) -> String? {
        let all = flatten(nodes).filter { $0.path != nil }
        let here = all.filter { $0.path == path }
        if !here.isEmpty {
            if let heading, !heading.isEmpty,
               let named = here.last(where: { $0.title.compare(heading, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
                return named.id
            }
            return here.first?.id
        }
        let order = Dictionary(documents.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        guard let index = order[path] else { return nil }
        var best: (index: Int, id: String)?
        for node in all {
            guard let p = node.path, let i = order[p], i < index else { continue }
            if let current = best, i < current.index { continue }
            best = (i, node.id)
        }
        return best?.id
    }
}
