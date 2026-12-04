import Foundation

/// Reads the few front-matter fields the app itself needs (title, authors, date) for exports and the
/// Files list. The reader page has the full parser (md-plugins.js) that drives the title block and
/// Document info; this follows the same rules for these keys.
nonisolated enum FrontMatter {
    struct Summary: Equatable, Sendable {
        var title: String?
        var authors: [String] = []
        /// As written, e.g. "2024-05-01".
        var date: String?
    }

    private static let authorKeys = ["author", "authors", "creator", "creators", "by"]
    private static let dateKeys = ["date", "created", "published", "pubdate", "publishdate", "created_at", "date_created", "creation_date"]

    static func summary(in text: String) -> Summary? {
        guard let fields = fields(in: text) else { return nil }
        func first(_ keys: [String]) -> [String]? {
            for key in keys { if let v = fields[key], !v.isEmpty { return v } }
            return nil
        }
        var summary = Summary()
        summary.title = first(["title"])?.first
        if let authors = first(authorKeys) {
            summary.authors = authors.count == 1 ? splitNames(authors[0]) : authors
        }
        summary.date = first(dateKeys)?.first
        return summary
    }

    /// The line after the closing fence, if the text starts with front matter (`---` or Hugo's `+++`).
    static func end(of lines: [Substring]) -> Int? {
        guard let fence = lines.first?.trimmingCharacters(in: .whitespaces), fence == "---" || fence == "+++" else { return nil }
        for i in lines.indices.dropFirst() {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t == fence || (fence == "---" && t == "...") { return i + 1 }
        }
        return nil
    }

    /// Top-level keys (lowercased) → their values: one item, or a list's items.
    static func fields(in text: String) -> [String: [String]]? {
        var source = Substring(text)
        if source.first == "\u{FEFF}" { source = source.dropFirst() }
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false).map { $0.last == "\r" ? $0.dropLast() : $0 }
        guard let end = end(of: lines) else { return nil }
        let body = Array(lines[1..<(end - 1)])
        let toml = lines[0].trimmingCharacters(in: .whitespaces) == "+++"
        var out: [String: [String]] = [:]
        var i = 0
        while i < body.count {
            let line = String(body[i])
            i += 1
            guard let first = line.first, !first.isWhitespace, first != "#", first != "-" else { continue }
            let separator: Character = toml ? "=" : ":"
            guard let at = line.firstIndex(of: separator) else { continue }
            let key = unquote(String(line[..<at])).lowercased()
            if key.isEmpty || out[key] != nil { continue }
            let rest = stripComment(String(line[line.index(after: at)...]))
            if !rest.isEmpty {
                if rest.hasPrefix("[") && rest.hasSuffix("]") {
                    out[key] = splitFlow(String(rest.dropFirst().dropLast())).map(unquote).filter { !$0.isEmpty }
                } else if rest.hasPrefix("|") || rest.hasPrefix(">") {
                    var text: [String] = []
                    while i < body.count, body[i].first?.isWhitespace == true || body[i].isEmpty {
                        text.append(body[i].trimmingCharacters(in: .whitespaces)); i += 1
                    }
                    out[key] = [text.joined(separator: rest.hasPrefix("|") ? "\n" : " ").trimmingCharacters(in: .whitespacesAndNewlines)]
                } else {
                    out[key] = [unquote(rest)]
                }
                continue
            }
            // Block list or map under the key.
            var items: [String] = []
            var nestedName: String?
            while i < body.count {
                let next = body[i]
                let trimmed = next.trimmingCharacters(in: .whitespaces)
                let indented = next.first?.isWhitespace == true
                guard indented || trimmed.isEmpty || next.hasPrefix("- ") || next == "-" else { break }
                i += 1
                if trimmed.hasPrefix("- ") || trimmed == "-" {
                    let item = stripComment(String(trimmed.dropFirst()))
                    if let name = mapValue(item, key: "name") {
                        items.append(unquote(name))
                    } else if item.wholeMatch(of: /[^"'\s][^:]*:(\s.*)?/) != nil {
                        items.append("") // a map item; its name may be on a following line
                    } else {
                        items.append(unquote(item))
                    }
                } else if let name = mapValue(trimmed, key: "name") {
                    if items.last == "" { items[items.count - 1] = unquote(name) }
                    else if items.isEmpty { nestedName = unquote(name) }
                }
            }
            items.removeAll(where: \.isEmpty)
            if !items.isEmpty { out[key] = items }
            else if let nestedName { out[key] = [nestedName] }
        }
        return out
    }

    /// "Ann, Bob and Cy" → three names.
    static func splitNames(_ text: String) -> [String] {
        let pattern = /\s*(?:,|;|\s+and\s+|\s+&\s+)\s*/
        return text.split(separator: pattern).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    // MARK: Helpers

    private static func mapValue(_ text: String, key: String) -> String? {
        guard text.hasPrefix(key + ":") else { return nil }
        let value = stripComment(String(text.dropFirst(key.count + 1)))
        return value.isEmpty ? nil : value
    }

    private static func stripComment(_ value: String) -> String {
        let v = value.trimmingCharacters(in: .whitespaces)
        if v.hasPrefix("\"") || v.hasPrefix("'") { return v }
        if let range = v.range(of: " #") { return String(v[..<range.lowerBound]).trimmingCharacters(in: .whitespaces) }
        return v
    }

    private static func unquote(_ value: String) -> String {
        let v = value.trimmingCharacters(in: .whitespaces)
        guard v.count >= 2, let f = v.first, f == "\"" || f == "'", v.last == f else { return v }
        let inner = String(v.dropFirst().dropLast())
        return f == "'" ? inner.replacingOccurrences(of: "''", with: "'") : inner.replacingOccurrences(of: "\\\"", with: "\"")
    }

    private static func splitFlow(_ inner: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var quote: Character?
        for ch in inner {
            if let q = quote {
                current.append(ch)
                if ch == q { quote = nil }
            } else if ch == "\"" || ch == "'" {
                quote = ch; current.append(ch)
            } else if ch == "," {
                parts.append(current); current = ""
            } else {
                current.append(ch)
            }
        }
        parts.append(current)
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
