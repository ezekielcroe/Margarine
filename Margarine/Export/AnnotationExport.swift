import Foundation

/// A snapshot of annotations ready to export. Plain values only, so the Markdown and JSON output
/// is pure and testable (see `AnnotationExporter` for how it is gathered from the store).
///
/// The JSON form is the full-fidelity backup: versioned, and holding everything needed to restore
/// the annotations later. Lines are 1-based there, as an editor shows them.
nonisolated struct AnnotationExport: Codable, Equatable, Sendable {
    static let formatID = "com.zhizhengyeo.margarine.annotations"
    /// 2 added tags and paragraph numbers; version 1 files still read.
    static let currentVersion = 2

    enum Scope: String, Codable, Sendable { case document, folder }

    struct App: Codable, Equatable, Sendable {
        var name: String
        var version: String
    }

    struct Folder: Codable, Equatable, Sendable {
        var id: UUID
        var name: String
    }

    struct Document: Codable, Equatable, Sendable {
        /// Relative to the folder root.
        var path: String
        var title: String
        /// From the document's front matter, when it has them. Left out of the JSON otherwise.
        var authors: [String]?
        /// The front-matter date as written (e.g. "2024-05-01").
        var date: String?
        var annotations: [Item]
    }

    struct Item: Codable, Equatable, Sendable {
        var id: UUID
        var kind: String
        var color: String
        var quote: String
        var prefix: String
        var suffix: String
        /// 1-based source line of the block the passage was in when it was highlighted.
        var line: Int
        /// The nearest heading above the passage, for reading the export; not needed to restore.
        var heading: String?
        var note: String
        var createdAt: Date
        var modifiedAt: Date
        /// The reader's tags, without "#". Missing in version 1.
        var tags: [String]? = nil
        /// "¶12": the paragraph number under its heading, when known.
        var paragraph: Int? = nil
    }

    /// How the Markdown export groups entries within each document.
    enum Grouping: String, CaseIterable, Codable, Sendable {
        case heading, date, tag
        var label: String {
            switch self {
            case .heading: "By Heading"
            case .date: "By Date"
            case .tag: "By Tag"
            }
        }
    }

    struct MarkdownOptions: Sendable {
        var grouping: Grouping = .heading
        /// A link from each entry back to its place (`margarine://open?…`, see DeepLink).
        var links = true
        /// YAML front matter (title, folder, date…), which note apps such as Obsidian read as properties.
        var frontMatter = true
    }

    var format = AnnotationExport.formatID
    var version = AnnotationExport.currentVersion
    var exportedAt: Date
    var app: App
    var scope: Scope
    var folder: Folder
    var documents: [Document]

    var count: Int { documents.reduce(0) { $0 + $1.annotations.count } }

    /// "Highlights and notes – Annotations", without characters that are awkward in file names.
    var suggestedFileName: String {
        let subject = scope == .document ? (documents.first?.title ?? folder.name) : folder.name
        let cleaned = subject
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|").union(.newlines))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        return "\(cleaned.isEmpty ? "Margarine" : cleaned) – Annotations"
    }
}

// MARK: - JSON

extension AnnotationExport {
    func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> AnnotationExport {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(AnnotationExport.self, from: data)
    }
}

// MARK: - Markdown

extension AnnotationExport {
    /// Human-readable: YAML front matter, then grouped by document and by heading (or date or tag);
    /// each highlight as a block quote with its colour and date, the note below, a link back to its
    /// place, and a link from each document to its file (relative to the folder root, so the links
    /// work when the export is saved there).
    func markdown(locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent,
                  options: MarkdownOptions = .init()) -> String {
        let dateStyle = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, timeZone: timeZone)
        let dayStyle = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: timeZone)
        var out: [String] = []

        let all = documents.flatMap(\.annotations)
        let bookmarkCount = all.filter { $0.kind == "bookmark" }.count
        let highlights = all.filter { $0.kind != "bookmark" }
        let notes = highlights.filter { !$0.note.isEmpty }.count
        var counts: [String] = []
        if !highlights.isEmpty || bookmarkCount == 0 {
            let noteText = notes > 0 ? " (\(notes) with \(notes == 1 ? "a note" : "notes"))" : ""
            counts.append(Self.plural(highlights.count, "highlight") + noteText)
        }
        if bookmarkCount > 0 { counts.append(Self.plural(bookmarkCount, "bookmark")) }
        let total = counts.count > 1 ? counts.dropLast().joined(separator: ", ") + " and " + counts.last! : counts.joined()
        let exported = "Exported from Margarine on \(exportedAt.formatted(dayStyle))."

        if options.frontMatter {
            out.append(contentsOf: yaml(timeZone: timeZone))
            out.append("")
        }

        switch scope {
        case .document:
            let document = documents.first
            out.append("# \(Self.escapeHeading(document?.title ?? folder.name))")
            out.append("")
            if let document {
                if let byline = Self.byline(document, locale: locale, timeZone: timeZone) {
                    out.append(byline)
                    out.append("")
                }
                out.append("\(total) from \(Self.link(document.path)) in *\(Self.escapeInline(folder.name))*. \(exported)")
            } else {
                out.append(exported)
            }
        case .folder:
            out.append("# \(Self.escapeHeading(folder.name))")
            out.append("")
            out.append("\(total) across \(Self.plural(documents.count, "document")). \(exported)")
        }

        let sectionLevel = scope == .document ? "##" : "###"
        for document in documents {
            if scope == .folder {
                out.append("")
                out.append("## \(Self.escapeHeading(document.title))")
                out.append("")
                if let byline = Self.byline(document, locale: locale, timeZone: timeZone) {
                    out.append(byline)
                    out.append("")
                }
                out.append(Self.link(document.path))
            }
            for section in Self.sections(document.annotations, by: options.grouping, dayStyle: dayStyle) {
                if let title = section.title {
                    out.append("")
                    out.append("\(sectionLevel) \(Self.escapeHeading(title))")
                }
                for item in section.items {
                    out.append(contentsOf: entry(item, in: document, options: options, dateStyle: dateStyle, dayStyle: dayStyle))
                }
            }
        }
        out.append("")
        return out.joined(separator: "\n")
    }

    /// Entries in sections: runs under the same heading (in reading order), days (oldest first), or
    /// tags (alphabetical, then untagged; an entry with two tags is under both).
    static func sections(_ items: [Item], by grouping: Grouping, dayStyle: Date.FormatStyle) -> [(title: String?, items: [Item])] {
        switch grouping {
        case .heading:
            var out: [(title: String?, items: [Item])] = []
            for item in items {
                if let last = out.last, last.title == item.heading { out[out.count - 1].items.append(item) }
                else { out.append((item.heading, [item])) }
            }
            return out
        case .date:
            var out: [(title: String?, items: [Item])] = []
            for item in items.sorted(by: { $0.createdAt < $1.createdAt }) {
                let day = item.createdAt.formatted(dayStyle)
                if let last = out.last, last.title == day { out[out.count - 1].items.append(item) }
                else { out.append((day, [item])) }
            }
            return out
        case .tag:
            let tags = Set(items.flatMap { $0.tags ?? [] }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            var out: [(title: String?, items: [Item])] = tags.map { tag in ("#" + tag, items.filter { ($0.tags ?? []).contains(tag) }) }
            let untagged = items.filter { ($0.tags ?? []).isEmpty }
            if !untagged.isEmpty { out.append((tags.isEmpty ? nil : "Untagged", untagged)) }
            return out
        }
    }

    private func entry(_ item: Item, in document: Document, options: MarkdownOptions,
                       dateStyle: Date.FormatStyle, dayStyle: Date.FormatStyle) -> [String] {
        var parts: [String] = []
        if let n = item.paragraph, n > 0 { parts.append("¶\(n)") }
        switch item.kind {
        case "bookmark": parts.append("Bookmark")
        default: parts.append("\(HighlightColorName.name(item.color)) highlight")
        }
        if let tags = item.tags, !tags.isEmpty { parts.append(tags.map { "#" + $0 }.joined(separator: " ")) }
        parts.append(item.createdAt.formatted(dateStyle))
        if item.modifiedAt.timeIntervalSince(item.createdAt) > 60 {
            parts.append("edited \(item.modifiedAt.formatted(dayStyle))")
        }
        if options.links {
            let url = DeepLink(folderID: folder.id, folderName: folder.name, path: document.path,
                               line: max(0, item.line - 1), annotationID: item.id).url
            parts.append("[Open](<\(url.absoluteString)>)")
        }
        let note = item.note.trimmingCharacters(in: .whitespacesAndNewlines)

        var out = [""]
        out.append(contentsOf: Self.blockQuote(item.quote))
        out.append("")
        out.append("*" + parts.joined(separator: " · ") + "*")
        if !note.isEmpty {
            out.append("")
            out.append((item.kind == "bookmark" ? "**Label:** " : "**Note:** ") + Self.hardBreaks(note))
        }
        return out
    }

    /// YAML front matter: what the export is of, for note apps' properties and search.
    private func yaml(timeZone: TimeZone) -> [String] {
        let day = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()
        var lines = ["---"]
        switch scope {
        case .document:
            let document = documents.first
            lines.append("title: \(Self.yamlString(document?.title ?? folder.name))")
            if let authors = document?.authors, !authors.isEmpty {
                lines.append("author: [\(authors.map(Self.yamlString).joined(separator: ", "))]")
            }
            if let path = document?.path { lines.append("source: \(Self.yamlString(path))") }
        case .folder:
            lines.append("title: \(Self.yamlString(folder.name))")
        }
        lines.append("folder: \(Self.yamlString(folder.name))")
        lines.append("exported: \(exportedAt.formatted(day))")
        lines.append("annotations: \(count)")
        lines.append("generator: \(Self.yamlString("\(app.name) \(app.version)"))")
        lines.append("---")
        return lines
    }

    static func yamlString(_ text: String) -> String {
        let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
        return "\"\(escaped)\""
    }

    private static func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

    /// `[name.md](<path/to/name.md>)`: the angle-bracket form allows spaces in the path.
    /// "*By Ann and Bob · 1 May 2024*", from the document's front matter.
    private static func byline(_ document: Document, locale: Locale, timeZone: TimeZone) -> String? {
        var parts: [String] = []
        if let authors = document.authors, !authors.isEmpty {
            parts.append("By " + authors.map(escapeInline).formatted(.list(type: .and).locale(locale)))
        }
        if let date = document.date?.trimmingCharacters(in: .whitespaces), !date.isEmpty {
            parts.append(escapeInline(formatDay(date, locale: locale, timeZone: timeZone)))
        }
        return parts.isEmpty ? nil : "*" + parts.joined(separator: " · ") + "*"
    }

    /// "2024-05-01" (optionally with a time) → "1 May 2024" in the locale; anything else as written.
    private static func formatDay(_ text: String, locale: Locale, timeZone: TimeZone) -> String {
        guard let match = text.prefixMatch(of: /(\d{4})-(\d{2})-(\d{2})(?=$|[T ])/),
              let y = Int(match.1), let m = Int(match.2), let d = Int(match.3) else { return text }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let day = calendar.date(from: DateComponents(year: y, month: m, day: d)) else { return text }
        return day.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: locale, calendar: calendar, timeZone: timeZone))
    }

    /// A link to the document's file. A chapter of a book links to the book; a chapter of a book
    /// added to the Library on its own has no file to link to.
    private static func link(_ path: String) -> String {
        var path = path
        let parts = path.split(separator: "/")
        if let book = parts.firstIndex(where: { $0.lowercased().hasSuffix(".epub") }) {
            path = parts[...book].joined(separator: "/")
        } else if !FolderScanner.isMarkdown(path) {
            return "*\(escapeInline((path as NSString).lastPathComponent))*"
        }
        let name = (path as NSString).lastPathComponent
        let target = path.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E")
        return "[\(escapeInline(name))](<\(target)>)"
    }

    private static func blockQuote(_ text: String) -> [String] {
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
        let quoted = lines.map { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? ">" : "> \(escapeLine(trimmed))"
        }
        // Keep single line breaks inside a paragraph (two trailing spaces = hard break).
        return quoted.enumerated().map { i, line in
            let next = i + 1 < quoted.count ? quoted[i + 1] : ">"
            return line != ">" && next != ">" ? line + "  " : line
        }
    }

    /// The note is the reader's own text and may be Markdown; only keep its single line breaks.
    private static func hardBreaks(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        return lines.enumerated().map { i, line in
            let next = i + 1 < lines.count ? lines[i + 1] : ""
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            return !blank && !next.trimmingCharacters(in: .whitespaces).isEmpty ? line + "  " : line
        }.joined(separator: "\n")
    }

    private static func escapeHeading(_ text: String) -> String {
        escapeInline(text.replacingOccurrences(of: "\n", with: " "))
    }

    /// Quotes are rendered text, not Markdown: escape what would otherwise turn into formatting.
    static func escapeInline(_ text: String) -> String {
        var out = ""
        for c in text {
            if "\\*_`[]<>".contains(c) { out.append("\\") }
            out.append(c)
        }
        return out
    }

    /// As `escapeInline`, plus characters that start a block at the beginning of a line.
    static func escapeLine(_ line: String) -> String {
        let escaped = escapeInline(line)
        if let first = escaped.first, "#>-+=|".contains(first) { return "\\" + escaped }
        // "1. text" or "1) text" would start an ordered list.
        let digits = escaped.prefix(while: \.isNumber)
        if !digits.isEmpty, digits.count <= 9 {
            let rest = escaped.dropFirst(digits.count)
            if let marker = rest.first, marker == "." || marker == ")",
               rest.dropFirst().first.map({ $0 == " " }) ?? true {
                return digits + "\\" + rest
            }
        }
        return escaped
    }
}

// MARK: - W3C Web Annotation

extension AnnotationExport {
    /// The W3C Web Annotation data model (JSON-LD): an AnnotationCollection whose items each have a
    /// TextQuoteSelector (the passage with the text before and after it) and a line FragmentSelector
    /// (RFC 5147) on the file's path relative to the folder. Tools that understand Web Annotations
    /// (Hypothesis-style quote anchoring) can re-find the passages; Margarine can import it back.
    func webAnnotations() throws -> Data {
        let iso = ISO8601DateFormatter()
        var items: [[String: Any]] = []
        for document in documents {
            for item in document.annotations {
                var body: [[String: Any]] = []
                let note = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
                if !note.isEmpty {
                    body.append(["type": "TextualBody", "value": note, "purpose": "commenting", "format": "text/markdown"])
                }
                for tag in item.tags ?? [] { body.append(["type": "TextualBody", "value": tag, "purpose": "tagging"]) }
                // The highlight colour.
                body.append(["type": "TextualBody", "value": item.color, "purpose": "classifying"])
                let selectors: [[String: Any]] = [
                    ["type": "TextQuoteSelector", "exact": item.quote, "prefix": item.prefix, "suffix": item.suffix],
                    ["type": "FragmentSelector", "conformsTo": "http://tools.ietf.org/rfc/rfc5147",
                     "value": "line=\(max(0, item.line - 1))"],
                ]
                var annotation: [String: Any] = [
                    "id": "urn:uuid:\(item.id.uuidString.lowercased())",
                    "type": "Annotation",
                    "motivation": item.kind == "bookmark" ? "bookmarking" : "highlighting",
                    "created": iso.string(from: item.createdAt),
                    "modified": iso.string(from: item.modifiedAt),
                    "target": ["source": document.path, "selector": selectors] as [String: Any],
                    "body": body,
                ]
                if let heading = item.heading { annotation["margarine:heading"] = heading }
                if let paragraph = item.paragraph, paragraph > 0 { annotation["margarine:paragraph"] = paragraph }
                annotation["margarine:kind"] = item.kind
                items.append(annotation)
            }
        }
        let collection: [String: Any] = [
            "@context": ["http://www.w3.org/ns/anno.jsonld", ["margarine": "https://margarine.app/ns#"]],
            "id": "urn:uuid:\(folder.id.uuidString.lowercased())",
            "type": "AnnotationCollection",
            "label": scope == .document ? (documents.first?.title ?? folder.name) : folder.name,
            "generator": ["type": "Software", "name": "\(app.name) \(app.version)"],
            "generated": iso.string(from: exportedAt),
            "total": items.count,
            "first": ["type": "AnnotationPage", "items": items] as [String: Any],
        ]
        return try JSONSerialization.data(withJSONObject: collection, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}

// MARK: - Import

extension AnnotationExport {
    struct Imported: Equatable, Sendable {
        var path: String
        var item: Item
    }

    enum ImportError: LocalizedError {
        case notAnExport
        var errorDescription: String? {
            "This file isn’t a Margarine export. Choose a JSON or Web Annotation file that Margarine exported."
        }
    }

    /// The annotations in a JSON export (Margarine's own, any version) or a Web Annotation export.
    static func importItems(from data: Data) throws -> [Imported] {
        if let export = try? decode(data), export.format == formatID {
            return export.documents.flatMap { doc in doc.annotations.map { Imported(path: doc.path, item: retiringPointNote($0)) } }
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ImportError.notAnExport }
        let list: [[String: Any]]
        if let first = object["first"] as? [String: Any], let items = first["items"] as? [[String: Any]] {
            list = items
        } else if let items = object["items"] as? [[String: Any]] {
            list = items
        } else if (object["type"] as? String) == "Annotation" {
            list = [object]
        } else {
            throw ImportError.notAnExport
        }
        let iso = ISO8601DateFormatter()
        let out = list.compactMap { a -> Imported? in
            guard let target = a["target"] as? [String: Any], let path = target["source"] as? String,
                  let selectors = target["selector"] as? [[String: Any]],
                  let quote = selectors.first(where: { $0["type"] as? String == "TextQuoteSelector" }),
                  let exact = quote["exact"] as? String else { return nil }
            let rawID = (a["id"] as? String ?? "").replacingOccurrences(of: "urn:uuid:", with: "")
            let bodies = (a["body"] as? [[String: Any]]) ?? ((a["body"] as? [String: Any]).map { [$0] } ?? [])
            func bodyValues(_ purpose: String) -> [String] {
                bodies.filter { $0["purpose"] as? String == purpose }.compactMap { $0["value"] as? String }
            }
            let motivation = a["motivation"] as? String
            // Anything that isn't a bookmark is a highlight, with its comment as the note.
            let kind = a["margarine:kind"] as? String ?? (motivation == "bookmarking" ? "bookmark" : "highlight")
            let line = selectors.first(where: { $0["type"] as? String == "FragmentSelector" })
                .flatMap { ($0["value"] as? String)?.split(separator: "=").last.flatMap { Int($0) } } ?? 0
            let created = (a["created"] as? String).flatMap(iso.date(from:)) ?? Date()
            return Imported(path: path, item: retiringPointNote(Item(
                id: UUID(uuidString: rawID) ?? UUID(),
                kind: kind,
                color: bodyValues("classifying").first ?? "yellow",
                quote: exact,
                prefix: quote["prefix"] as? String ?? "",
                suffix: quote["suffix"] as? String ?? "",
                line: line + 1,
                heading: a["margarine:heading"] as? String,
                note: bodyValues("commenting").first ?? "",
                createdAt: created,
                modifiedAt: (a["modified"] as? String).flatMap(iso.date(from:)) ?? created,
                tags: bodyValues("tagging"),
                paragraph: a["margarine:paragraph"] as? Int
            )))
        }
        if out.isEmpty && !list.isEmpty { throw ImportError.notAnExport }
        return out
    }

    /// Margarine briefly had "pinned notes" (kind "note": a note at a place, its quote the first words
    /// there). They are read as bookmarks labelled with the note, so nothing written in one is lost.
    static func retiringPointNote(_ item: Item) -> Item {
        guard item.kind == "note" else { return item }
        var out = item
        out.kind = "bookmark"
        out.color = "yellow"
        return out
    }
}

/// Display names for the stored colour identifiers (kept here so the export stays UI-free).
nonisolated enum HighlightColorName {
    static func name(_ id: String) -> String { id.prefix(1).uppercased() + id.dropFirst() }
}

// MARK: - Headings in Markdown source

/// A light scan of a Markdown file's headings, used to group exported highlights by section. It
/// follows the reader's line numbering (0-based, front matter included) and skips code blocks.
nonisolated enum MarkdownOutline {
    struct Heading: Equatable, Sendable {
        var line: Int
        var level: Int
        var text: String
    }

    static func headings(in text: String) -> [Heading] {
        let lines = sourceLines(text)
        var out: [Heading] = []
        var i = FrontMatter.end(of: lines) ?? 0
        var fence: (char: Character, count: Int)?
        var paragraphStart: Int?

        while i < lines.count {
            let raw = lines[i]
            let indent = raw.prefix(while: { $0 == " " }).count
            let body = raw.dropFirst(indent)
            defer { i += 1 }

            if let open = fence {
                if indent <= 3, body.first == open.char {
                    let run = body.prefix(while: { $0 == open.char }).count
                    if run >= open.count, body.dropFirst(run).allSatisfy(\.isWhitespace) { fence = nil }
                }
                continue
            }
            if indent <= 3, let c = body.first, c == "`" || c == "~" {
                let run = body.prefix(while: { $0 == c }).count
                if run >= 3, !(c == "`" && body.dropFirst(run).contains("`")) {
                    fence = (c, run)
                    paragraphStart = nil
                    continue
                }
            }
            if body.allSatisfy(\.isWhitespace) {
                paragraphStart = nil
                continue
            }
            if indent >= 4, paragraphStart == nil { continue } // indented code

            if indent <= 3, body.first == "#" {
                let hashes = body.prefix(while: { $0 == "#" }).count
                let rest = body.dropFirst(hashes)
                if hashes <= 6, rest.first.map({ $0 == " " || $0 == "\t" }) ?? true {
                    let content = stripClosingHashes(String(rest))
                    out.append(Heading(line: i, level: hashes, text: plainText(content)))
                    paragraphStart = nil
                    continue
                }
            }
            if indent <= 3, let start = paragraphStart, let level = setextLevel(body) {
                let content = lines[start..<i].map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                out.append(Heading(line: start, level: level, text: plainText(content)))
                paragraphStart = nil
                continue
            }
            if paragraphStart == nil, !startsOtherBlock(body) { paragraphStart = i }
        }
        return out.filter { !$0.text.isEmpty }
    }

    /// The front matter `title:`, else the first top-level heading.
    static func title(in text: String) -> String? {
        if let title = FrontMatter.summary(in: text)?.title, !title.isEmpty { return title }
        return headings(in: text).first(where: { $0.level == 1 })?.text
    }

    /// The heading a 0-based source line falls under.
    static func heading(before line: Int, in headings: [Heading]) -> Heading? {
        headings.last(where: { $0.line <= line })
    }

    // MARK: Helpers

    private static func sourceLines(_ text: String) -> [Substring] {
        var text = Substring(text)
        if text.first == "\u{FEFF}" { text = text.dropFirst() }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.last == "\r" ? line.dropLast() : line
        }
    }

    private static func setextLevel(_ body: Substring) -> Int? {
        let t = body.trimmingCharacters(in: .whitespaces)
        guard let c = t.first, c == "=" || c == "-", t.allSatisfy({ $0 == c }) else { return nil }
        return c == "=" ? 1 : 2
    }

    /// Lines that can't be the first line of a setext heading's paragraph.
    private static func startsOtherBlock(_ body: Substring) -> Bool {
        guard let c = body.first else { return true }
        if ">|<".contains(c) { return true }
        if "-*+".contains(c), body.dropFirst().first.map({ $0 == " " || $0 == "\t" }) ?? true { return true }
        let digits = body.prefix(while: \.isNumber)
        if !digits.isEmpty, let marker = body.dropFirst(digits.count).first, marker == "." || marker == ")" { return true }
        return false
    }

    private static func stripClosingHashes(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespaces)
        let trailing = t.reversed().prefix(while: { $0 == "#" }).count
        if trailing > 0 {
            let before = t.dropLast(trailing)
            if before.isEmpty || before.last == " " || before.last == "\t" { t = String(before) }
        }
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// Heading source → the text the reader shows: links, emphasis and code markers removed.
    static func plainText(_ source: String) -> String {
        var t = source
        t = t.replacing(/\[\[(?:[^\]|]*\|)?([^\]]*)\]\]/) { String($0.output.1) }      // [[page|label]]
        t = t.replacing(/!?\[([^\]]*)\]\([^)]*\)/) { String($0.output.1) }             // [text](url)
        t = t.replacing(/<[^>]+>/, with: "")                                            // inline HTML
        for marker in ["**", "__", "~~", "==", "`"] { t = t.replacingOccurrences(of: marker, with: "") }
        t = t.replacing(/(^|[\s(])\*(\S[^*]*)\*/) { "\($0.output.1)\($0.output.2)" }    // *em*
        t = t.replacing(/(^|[\s(])_(\S[^_]*)_(?=$|[\s).,;:!?])/) { "\($0.output.1)\($0.output.2)" } // _em_
        t = t.replacing(/\\([!-\/:-@\[-`{-~])/) { String($0.output.1) }                // \* → *
        for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: entity, with: character)
        }
        return t.replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
    }
}
