import Foundation

/// A snapshot of annotations ready to export. Plain values only, so the Markdown and JSON output
/// is pure and testable (see `AnnotationExporter` for how it is gathered from the store).
///
/// The JSON form is the full-fidelity backup: versioned, and holding everything needed to restore
/// the annotations later. Lines are 1-based there, as an editor shows them.
nonisolated struct AnnotationExport: Codable, Equatable, Sendable {
    static let formatID = "com.zhizhengyeo.margarine.annotations"
    static let currentVersion = 1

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
    /// Human-readable: grouped by document, then by heading; each highlight as a block quote with its
    /// colour and date, the note below, and a link from each document to its file (relative to the
    /// folder root, so the links work when the export is saved there).
    func markdown(locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        let dateStyle = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, timeZone: timeZone)
        let dayStyle = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: timeZone)
        var out: [String] = []

        let all = documents.flatMap(\.annotations)
        let highlights = all.filter { $0.kind != "bookmark" }
        let bookmarkCount = all.count - highlights.count
        let notes = highlights.filter { !$0.note.isEmpty }.count
        var counts: [String] = []
        if !highlights.isEmpty || bookmarkCount == 0 {
            let noteText = notes > 0 ? " (\(notes) with \(notes == 1 ? "a note" : "notes"))" : ""
            counts.append(Self.plural(highlights.count, "highlight") + noteText)
        }
        if bookmarkCount > 0 { counts.append(Self.plural(bookmarkCount, "bookmark")) }
        let total = counts.joined(separator: " and ")
        let exported = "Exported from Margarine on \(exportedAt.formatted(dayStyle))."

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
            var currentHeading: String?? = .none
            for item in document.annotations {
                if currentHeading != .some(item.heading) {
                    currentHeading = .some(item.heading)
                    if let heading = item.heading {
                        out.append("")
                        out.append("\(sectionLevel) \(Self.escapeHeading(heading))")
                    }
                }
                out.append("")
                out.append(contentsOf: Self.blockQuote(item.quote))
                out.append("")
                out.append("*\(Self.meta(item, dateStyle: dateStyle, dayStyle: dayStyle))*")
                let note = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
                if !note.isEmpty {
                    out.append("")
                    out.append((item.kind == "bookmark" ? "**Label:** " : "**Note:** ") + Self.hardBreaks(note))
                }
            }
        }
        out.append("")
        return out.joined(separator: "\n")
    }

    private static func meta(_ item: Item, dateStyle: Date.FormatStyle, dayStyle: Date.FormatStyle) -> String {
        let what = item.kind == "bookmark"
            ? "Bookmark"
            : "\(HighlightColorName.name(item.color)) highlight"
        var parts = [what, item.createdAt.formatted(dateStyle)]
        if item.modifiedAt.timeIntervalSince(item.createdAt) > 60 {
            parts.append("edited \(item.modifiedAt.formatted(dayStyle))")
        }
        return parts.joined(separator: " · ")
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

    private static func link(_ path: String) -> String {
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
        var i = frontMatterEnd(lines) ?? 0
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

    /// The line after closing front matter, if the file starts with it (matches the reader's rule).
    private static func frontMatterEnd(_ lines: [Substring]) -> Int? {
        FrontMatter.end(of: lines)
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
        return t.replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
    }
}
