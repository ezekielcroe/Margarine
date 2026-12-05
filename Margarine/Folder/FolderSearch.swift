import Foundation

/// Where Find looks.
enum FindScope: String, CaseIterable, Identifiable {
    case document, folder, notes
    var id: String { rawValue }

    var label: String {
        switch self {
        case .document: "This Document"
        case .folder: "Whole Folder"
        case .notes: "Notes and Highlights"
        }
    }

    var prompt: String {
        switch self {
        case .document: "Find in document"
        case .folder: "Search folder"
        case .notes: "Search notes and highlights"
        }
    }

    var symbol: String {
        switch self {
        case .document: "doc.text.magnifyingglass"
        case .folder: "folder"
        case .notes: "highlighter"
        }
    }
}

/// Full-text search over a folder's Markdown, line by line, on the text as the reader shows it
/// (link targets, emphasis markers and the like removed). Case, accents and curly quotes are ignored.
/// An exact phrase is looked for first; with no exact match anywhere, lines holding every word are
/// shown instead.
nonisolated enum FolderSearch {
    struct Document: Sendable {
        var path: String
        var title: String
        var lines: [String]
        var headings: [MarkdownOutline.Heading]
        /// Lines before this are front matter, not shown as text.
        var bodyStart: Int
    }

    struct Hit: Identifiable, Equatable, Sendable {
        var id: String { "\(path)#\(line)" }
        var path: String
        /// 0-based source line.
        var line: Int
        var heading: String?
        var snippet: String
        /// The matched words within `snippet` (empty for an all-words match).
        var match: Range<String.Index>?
    }

    struct Group: Identifiable, Equatable, Sendable {
        var id: String { path }
        var path: String
        var title: String
        var hits: [Hit]
    }

    struct Result: Equatable, Sendable {
        var groups: [Group]
        var count: Int
        /// The phrase wasn't found; these lines hold all its words.
        var allWords: Bool
        /// More hits than shown.
        var truncated: Bool
    }

    static let limit = 300

    static func document(path: String, title: String, text: String) -> Document {
        var source = Substring(text)
        if source.first == "\u{FEFF}" { source = source.dropFirst() }
        let raw = source.split(separator: "\n", omittingEmptySubsequences: false).map { $0.last == "\r" ? $0.dropLast() : $0 }
        return Document(path: path, title: title, lines: raw.map(String.init),
                        headings: MarkdownOutline.headings(in: text), bodyStart: FrontMatter.end(of: raw) ?? 0)
    }

    static func search(_ query: String, in documents: [Document]) -> Result {
        let phrase = fold(query.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        guard !phrase.isEmpty else { return Result(groups: [], count: 0, allWords: false, truncated: false) }
        let exact = run(documents) { text in text.range(of: phrase).map { [$0] } }
        if exact.count > 0 { return exact }
        let words = phrase.split(separator: " ").map(String.init)
        guard words.count > 1 else { return exact }
        var result = run(documents) { text in words.allSatisfy { text.contains($0) } ? [] : nil }
        result.allWords = true
        return result
    }

    /// `matcher` gets a folded line and returns the matched range (or [] for a match with no single
    /// range), or nil for no match.
    private static func run(_ documents: [Document], matcher: (String) -> [Range<String.Index>]?) -> Result {
        var groups: [Group] = []
        var count = 0
        var truncated = false
        outer: for doc in documents {
            var hits: [Hit] = []
            var fence: Character?
            for i in doc.bodyStart..<doc.lines.count {
                let raw = doc.lines[i]
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                // Code is searched as written; everything else as the reader shows it.
                if let f = fence {
                    if trimmed.hasPrefix(String(repeating: f, count: 3)) { fence = nil; continue }
                } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                    fence = trimmed.first
                    continue
                }
                let shown = fence == nil ? MarkdownOutline.plainText(stripBlockMarkers(raw)) : trimmed
                guard !shown.isEmpty else { continue }
                let folded = fold(shown)
                guard let ranges = matcher(folded) else { continue }
                if count >= limit { truncated = true; break outer }
                count += 1
                var hit = Hit(path: doc.path, line: i,
                              heading: MarkdownOutline.heading(before: i, in: doc.headings)?.text,
                              snippet: shown, match: nil)
                // Folding keeps one character per character, so offsets carry over to the shown text.
                if let r = ranges.first {
                    let start = folded.distance(from: folded.startIndex, to: r.lowerBound)
                    let length = folded.distance(from: r.lowerBound, to: r.upperBound)
                    (hit.snippet, hit.match) = excerpt(shown, start: start, length: length)
                } else {
                    hit.snippet = String(shown.prefix(160))
                }
                hits.append(hit)
            }
            if !hits.isEmpty { groups.append(Group(path: doc.path, title: doc.title, hits: hits)) }
        }
        return Result(groups: groups, count: count, allWords: false, truncated: truncated)
    }

    /// Up to about 60 characters either side of the match, cut at word boundaries.
    static func excerpt(_ text: String, start: Int, length: Int) -> (String, Range<String.Index>) {
        let chars = Array(text)
        guard start >= 0, start + length <= chars.count else {
            return (text, text.startIndex..<text.startIndex)
        }
        var from = max(0, start - 60)
        if from > 0, let space = chars[from..<start].firstIndex(of: " ") { from = space + 1 }
        var to = min(chars.count, start + length + 60)
        if to < chars.count, let space = chars[(start + length)..<to].lastIndex(of: " ") { to = space }
        let prefix = from > 0 ? "…" : ""
        let suffix = to < chars.count ? "…" : ""
        let body = String(chars[from..<to])
        let out = prefix + body + suffix
        let lower = out.index(out.startIndex, offsetBy: prefix.count + (start - from))
        let upper = out.index(lower, offsetBy: length)
        return (out, lower..<upper)
    }

    /// "## Heading", "> quote", "- item", "1. item", "| cell |" → the text alone.
    static func stripBlockMarkers(_ line: String) -> String {
        var t = Substring(line).drop(while: { $0 == " " || $0 == "\t" })
        while t.first == ">" { t = t.dropFirst().drop(while: { $0 == " " }) }
        if t.first == "#" {
            let hashes = t.prefix(while: { $0 == "#" }).count
            if hashes <= 6, t.dropFirst(hashes).first == " " { t = t.dropFirst(hashes + 1) }
        }
        if let c = t.first, "-*+".contains(c), t.dropFirst().first == " " { t = t.dropFirst(2) }
        let digits = t.prefix(while: \.isNumber).count
        if digits > 0, digits < 10, let m = t.dropFirst(digits).first, m == "." || m == ")", t.dropFirst(digits + 1).first == " " {
            t = t.dropFirst(digits + 2)
        }
        if t.hasPrefix("[ ] ") || t.hasPrefix("[x] ") || t.hasPrefix("[X] ") { t = t.dropFirst(4) }
        var s = String(t)
        // Footnotes: "[^1]: text" → "text"; "word[^1]" → "word".
        s = s.replacing(/^\[\^[^\]\s]+\]:\s*/, with: "")
        s = s.replacing(/\[\^[^\]\s]+\]/, with: "")
        if s.hasPrefix("|") { s = s.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " · ") }
        return s
    }

    /// One character for one character: lowercase, no accents, straight quotes and dashes.
    static func fold(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for c in text {
            switch c {
            case "\u{2018}", "\u{2019}", "\u{02BC}": out.append("'")
            case "\u{201C}", "\u{201D}": out.append("\"")
            case "\u{2013}", "\u{2014}": out.append("-")
            default:
                let folded = String(c).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                out.append(folded.count == 1 ? Character(folded) : Character(String(c).lowercased().count == 1 ? String(c).lowercased() : String(c)))
            }
        }
        return out
    }
}
