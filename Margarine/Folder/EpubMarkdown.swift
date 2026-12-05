import Foundation

/// Converts an EPUB chapter (XHTML) to Markdown, so a book reads, highlights, searches and exports
/// like any other document. It keeps the structure (headings, paragraphs, quotes, lists, tables,
/// code, images, links, footnotes) and drops the book's own styling: Margarine's typography takes
/// over. Text is escaped, so nothing in a book turns into Markdown it didn't mean.
///
/// Links keep their hrefs as written in the book: chapters live at their archive paths, so the
/// reader resolves them like links between files. Footnotes the book marks as such (EPUB 3's
/// `epub:type="noteref"`) or that look like them (a short number in superscript pointing into the
/// same chapter) become Markdown footnotes; notes in another file stay ordinary links.
nonisolated enum EpubMarkdown {
    /// - Parameters:
    ///   - entry: the chapter's archive path, to recognise links into the same chapter.
    ///   - targets: ids in this chapter that a link points to; they get anchors.
    static func convert(_ xhtml: String, entry: String, targets: Set<String>) -> String {
        let root = HTMLTree.parse(xhtml)
        let body = root.first(named: "body") ?? root
        let markdown = ChapterConverter(entry: entry, targets: targets, body: body).run()
        return markdown.isEmpty ? "*This page has no text.*\n" : markdown + "\n"
    }

    /// Text escaped so that it shows as written: no emphasis, links, maths, HTML or entities.
    static func escapeText(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        let chars = Array(text)
        for (i, c) in chars.enumerated() {
            let previous: Character? = i > 0 ? chars[i - 1] : nil
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            switch c {
            case "\\", "*", "[", "]", "`", "$":
                out.append("\\")
                out.append(c)
            case "_":
                // Inside a word an underscore never makes emphasis.
                let inWord = (previous?.isLetter == true || previous?.isNumber == true) && (next?.isLetter == true || next?.isNumber == true)
                if !inWord { out.append("\\") }
                out.append(c)
            case "~":
                if previous == "~" || next == "~" { out.append("\\") }
                out.append(c)
            case "<":
                out += "&lt;"
            case "&":
                out += next.map { $0.isLetter || $0 == "#" } == true ? "&amp;" : "&"
            default:
                out.append(c)
            }
        }
        return out
    }

    /// A heading's text, escaped, on one line.
    static func escapeHeading(_ text: String) -> String {
        var out = escapeText(text.split(whereSeparator: \.isNewline).joined(separator: " "))
        if out.hasSuffix("#") { out = String(out.dropLast()) + "\\#" }
        return out
    }
}

nonisolated private final class ChapterConverter {
    /// Stands for a line break (<br>) while a paragraph is built; becomes "\" + newline.
    static let lineBreak: Character = "\u{E000}"

    static let blockNames: Set<String> = [
        "address", "article", "aside", "blockquote", "body", "caption", "center", "dd", "details", "dialog", "div",
        "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6",
        "head", "header", "hgroup", "hr", "li", "main", "nav", "ol", "p", "pre", "section", "summary", "table", "ul",
    ]
    static let ignored: Set<String> = ["head", "script", "style", "title", "template", "noscript"]

    let entry: String
    let entryDir: String
    let targets: Set<String>
    let body: HTMLNode

    private var emitted: Set<String> = []
    /// Note references (links) → their labels.
    private var refLabels: [ObjectIdentifier: String] = [:]
    /// Notes, which leave the text and go to the end as footnotes, in order of first reference.
    private var notes: [(label: String, node: HTMLNode)] = []
    private var noteNodes: [ObjectIdentifier: String] = [:]
    private var usedLabels: Set<String> = []
    /// Links not to show: a note's own number and its link back to the text.
    private var hidden: Set<ObjectIdentifier> = []

    init(entry: String, targets: Set<String>, body: HTMLNode) {
        self.entry = entry
        self.entryDir = EpubBook.directory(of: entry)
        self.targets = targets
        self.body = body
    }

    func run() -> String {
        findNotes()
        var out = blocks(of: body)
        for note in notes {
            var content = blocks(of: note.node)
            if !content.isEmpty {
                // What is left of "1. " or "[1] " once the number link is gone.
                content[0] = String(content[0].drop { " .:)]\u{00A0}".contains($0) })
                if content[0].isEmpty { content.removeFirst() }
            }
            let text = content.isEmpty ? "…" : content.joined(separator: "\n\n")
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let indented = lines.enumerated().map { i, line in i == 0 || line.isEmpty ? String(line) : "    " + line }
            out.append("[^\(note.label)]: " + indented.joined(separator: "\n"))
        }
        return out.joined(separator: "\n\n")
    }

    // MARK: Footnotes

    private func findNotes() {
        var byID: [String: HTMLNode] = [:]
        for node in body.descendants(where: { $0.attr("id") != nil }) where byID[node.attr("id")!] == nil {
            byID[node.attr("id")!] = node
        }
        for link in body.all(named: "a") {
            guard let href = link.attr("href"), let fragment = sameChapterFragment(href),
                  let target = byID[fragment] else { continue }
            let typed = link.epubTypes.contains("noteref") || link.roles.contains("doc-noteref")
            let text = link.flatText.trimmingCharacters(in: CharacterSet(charactersIn: "[]() \u{00A0}"))
            if !typed {
                let superscript = link.hasAncestor { $0.localName == "sup" } || link.first(named: "sup") != nil
                let short = !text.isEmpty && text.count <= 4
                    && (text.allSatisfy(\.isNumber) || text.allSatisfy { "*†‡§¶".contains($0) }
                        || (text.count <= 2 && text.allSatisfy { $0.isASCII && $0.isLetter }))
                guard superscript && short else { continue }
            }
            guard let note = noteNode(for: target), !link.hasAncestor(where: { $0 === note }) else { continue }
            let key = ObjectIdentifier(note)
            let label: String
            if let existing = noteNodes[key] {
                label = existing
            } else {
                label = uniqueLabel(text)
                noteNodes[key] = label
                notes.append((label, note))
                hideNoteLinks(in: note, number: text, refID: link.attr("id"))
            }
            refLabels[ObjectIdentifier(link)] = label
        }
    }

    /// The element holding the note a reference points to: the nearest element marked as a note,
    /// else the paragraph (or list item, or block) around the target. Never a whole section.
    private func noteNode(for target: HTMLNode) -> HTMLNode? {
        func isNote(_ node: HTMLNode) -> Bool {
            node.epubTypes.contains { ["footnote", "endnote", "rearnote", "note"].contains($0) }
                || node.roles.contains { ["doc-footnote", "doc-endnote"].contains($0) }
        }
        var node: HTMLNode? = target
        for _ in 0..<4 {
            guard let n = node, n !== body else { break }
            if isNote(n) { return n.flatText.count < 6000 ? n : nil }
            node = n.parent
        }
        node = target
        while let n = node, n !== body {
            if ["p", "li", "div", "aside", "dd"].contains(n.localName) { return n.flatText.count < 3000 ? n : nil }
            if ["section", "article", "h1", "h2", "h3", "h4", "h5", "h6"].contains(n.localName) { return nil }
            node = n.parent
        }
        return nil
    }

    private func hideNoteLinks(in note: HTMLNode, number: String, refID: String?) {
        for link in note.all(named: "a") {
            let text = link.flatText.trimmingCharacters(in: CharacterSet(charactersIn: "[]().: \u{00A0}"))
            let href = link.attr("href") ?? ""
            let back = link.epubTypes.contains("backlink") || link.roles.contains("doc-backlink")
                || (refID != nil && sameChapterFragment(href) == refID)
                || ["↩", "↩︎", "↑", "^", "Back", "back"].contains(text)
            if back || (!href.isEmpty && !number.isEmpty && text == number) {
                hidden.insert(ObjectIdentifier(link))
            }
        }
    }

    private func uniqueLabel(_ text: String) -> String {
        var base = String(text.filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
        if base.isEmpty { base = "n\(notes.count + 1)" }
        var label = base
        var n = 2
        while usedLabels.contains(label) {
            label = "\(base)-\(n)"
            n += 1
        }
        usedLabels.insert(label)
        return label
    }

    /// The id an href points to when it points into this chapter.
    private func sameChapterFragment(_ href: String) -> String? {
        guard !EpubBook.hasScheme(href), let hash = href.firstIndex(of: "#") else { return nil }
        let path = String(href[..<hash])
        let fragment = String(href[href.index(after: hash)...])
        guard !fragment.isEmpty else { return nil }
        if path.isEmpty || EpubBook.resolve(path, from: entryDir).caseInsensitiveCompare(entry) == .orderedSame {
            return fragment.removingPercentEncoding ?? fragment
        }
        return nil
    }

    private func isHidden(_ node: HTMLNode) -> Bool {
        let key = ObjectIdentifier(node)
        return noteNodes[key] != nil || hidden.contains(key) || Self.ignored.contains(node.localName)
    }

    // MARK: Anchors

    /// The element's id when a link points to it and it has no anchor yet.
    private func anchorID(_ node: HTMLNode) -> String? {
        guard let id = node.attr("id") ?? (node.localName == "a" ? node.attr("name") : nil),
              targets.contains(id), emitted.insert(id).inserted else { return nil }
        return id
    }

    private func anchorTag(_ id: String?) -> String {
        guard let id else { return "" }
        return "<a id=\"\(Self.attributeEscape(id))\"></a>"
    }

    /// Puts an anchor at the start of a block's Markdown: inside a paragraph or heading, else as an
    /// empty <div> before it.
    private func withAnchor(_ id: String?, _ blocks: [String]) -> [String] {
        guard let id else { return blocks }
        guard var first = blocks.first else { return ["<div id=\"\(Self.attributeEscape(id))\"></div>"] }
        if let heading = first.range(of: #"^#{1,6} "#, options: .regularExpression) {
            first.insert(contentsOf: anchorTag(id), at: heading.upperBound)
            return [first] + blocks.dropFirst()
        }
        let structural = first.range(of: #"^(?:[-+*] |\d{1,9}[.)](?: |$)|>|```|\||<|\*\*\*$|\[\^)"#, options: .regularExpression) != nil
        if structural { return ["<div id=\"\(Self.attributeEscape(id))\"></div>"] + blocks }
        return [anchorTag(id) + first] + blocks.dropFirst()
    }

    // MARK: Blocks

    /// The Markdown blocks inside an element: block children convert on their own; runs of text and
    /// inline elements between them become paragraphs.
    func blocks(of container: HTMLNode) -> [String] {
        var out: [String] = []
        var run: [HTMLNode.Child] = []
        func flush() {
            let text = paragraph(inline(run))
            if !text.isEmpty { out.append(text) }
            run.removeAll()
        }
        for child in container.children {
            if case .element(let element) = child {
                if isHidden(element) { continue }
                if Self.blockNames.contains(element.localName) {
                    flush()
                    out.append(contentsOf: block(element))
                    continue
                }
            }
            run.append(child)
        }
        flush()
        return out
    }

    private func block(_ element: HTMLNode) -> [String] {
        let name = element.localName
        let anchor = anchorID(element)
        switch name {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let level = Int(name.dropFirst()) ?? 2
            let text = oneLine(inline(element.children))
            guard !text.isEmpty else { return withAnchor(anchor, []) }
            return [String(repeating: "#", count: level) + " " + anchorTag(anchor) + text]
        case "blockquote":
            let inner = blocks(of: element)
            guard !inner.isEmpty else { return withAnchor(anchor, []) }
            let quoted = inner.joined(separator: "\n\n").split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
            return withAnchor(anchor, [quoted])
        case "ul", "ol":
            return withAnchor(anchor, list(element, ordered: name == "ol"))
        case "dl":
            var out: [String] = []
            for child in element.elements where !isHidden(child) {
                if child.localName == "dt" {
                    let term = oneLine(inline(child.children))
                    if !term.isEmpty { out.append(withAnchor(anchorID(child), [emphasis(term, marker: "**", tag: "strong", plain: child.flatText)]).joined(separator: "\n\n")) }
                } else {
                    out.append(contentsOf: block(child))
                }
            }
            return withAnchor(anchor, out)
        case "pre":
            var code = rawText(element)
            if code.hasPrefix("\n") { code.removeFirst() }
            while let last = code.last, last.isWhitespace { code.removeLast() }
            guard !code.isEmpty else { return withAnchor(anchor, []) }
            let fence = String(repeating: "`", count: max(3, Self.longestRun(of: "`", in: code) + 1))
            return withAnchor(anchor, [fence + "\n" + code + "\n" + fence])
        case "hr":
            // Never "---": at the top of a chapter it would start front matter.
            return withAnchor(anchor, ["***"])
        case "table":
            return withAnchor(anchor, table(element))
        case "figcaption", "caption":
            let text = paragraph(inline(element.children))
            guard !text.isEmpty else { return withAnchor(anchor, []) }
            return withAnchor(anchor, [emphasis(text, marker: "*", tag: "em", plain: element.flatText)])
        default:
            return withAnchor(anchor, blocks(of: element))
        }
    }

    private func list(_ element: HTMLNode, ordered: Bool) -> [String] {
        var items: [[String]] = []
        for child in element.children {
            switch child {
            case .element(let item):
                if isHidden(item) { continue }
                if item.localName == "li" {
                    items.append(withAnchor(anchorID(item), blocks(of: item)))
                } else if Self.blockNames.contains(item.localName) {
                    // A list straight inside a list (invalid, but common): it belongs to the item before.
                    if items.isEmpty { items.append([]) }
                    items[items.count - 1].append(contentsOf: block(item))
                } else {
                    let text = paragraph(inline([child]))
                    if text.isEmpty { continue }
                    if items.isEmpty { items.append([]) }
                    items[items.count - 1].append(text)
                }
            case .text(let text):
                let trimmed = paragraph(inline([.text(text)]))
                if trimmed.isEmpty { continue }
                if items.isEmpty { items.append([]) }
                items[items.count - 1].append(trimmed)
            }
        }
        guard !items.isEmpty else { return [] }

        func isList(_ block: String) -> Bool { block.range(of: #"^(?:- |\d{1,9}\. )"#, options: .regularExpression) != nil }
        // Tight unless an item holds more than a paragraph and its sublists.
        let loose = items.contains { item in
            item.enumerated().contains { i, block in i > 0 && !isList(block) }
        }
        var number = ordered ? max(0, Int(element.attr("start") ?? "") ?? 1) : 0
        var rendered: [String] = []
        for item in items {
            let marker = ordered ? "\(number)." : "-"
            number += 1
            var content = ""
            for (i, block) in item.enumerated() {
                if i > 0 { content += (!loose && isList(block)) ? "\n" : "\n\n" }
                content += block
            }
            let indent = String(repeating: " ", count: marker.count + 1)
            let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
            var text = lines.first.map { $0.isEmpty ? marker : marker + " " + $0 } ?? marker
            for line in lines.dropFirst() { text += "\n" + (line.isEmpty ? "" : indent + line) }
            rendered.append(text)
        }
        return [rendered.joined(separator: loose ? "\n\n" : "\n")]
    }

    private func table(_ element: HTMLNode) -> [String] {
        var rows: [[HTMLNode]] = []
        var caption: [String] = []
        func collect(_ node: HTMLNode) {
            for child in node.elements where !isHidden(child) {
                switch child.localName {
                case "tr": rows.append(child.elements.filter { $0.localName == "td" || $0.localName == "th" })
                case "thead", "tbody", "tfoot": collect(child)
                case "caption": caption = block(child)
                default: break
                }
            }
        }
        collect(element)
        rows.removeAll { $0.isEmpty }
        guard !rows.isEmpty else { return caption }

        func span(_ cell: HTMLNode, _ name: String) -> Int { Int(cell.attr(name) ?? "") ?? 1 }
        let complex = rows.joined().contains { span($0, "colspan") > 1 || span($0, "rowspan") > 1 || $0.first(named: "table") != nil }
        if complex {
            // Merged cells don't fit a Markdown table: an HTML one keeps their shape, without markup inside.
            var html = ["<table>"]
            for row in rows {
                let cells = row.map { cell -> String in
                    var attributes = ""
                    if span(cell, "colspan") > 1 { attributes += " colspan=\"\(span(cell, "colspan"))\"" }
                    if span(cell, "rowspan") > 1 { attributes += " rowspan=\"\(span(cell, "rowspan"))\"" }
                    let tag = cell.localName
                    return "<\(tag)\(attributes)>\(Self.htmlEscape(cell.flatText))</\(tag)>"
                }
                html.append("<tr>" + cells.joined() + "</tr>")
            }
            html.append("</table>")
            return caption + [html.joined(separator: "\n")]
        }

        let width = rows.map(\.count).max() ?? 1
        func cellText(_ cell: HTMLNode) -> String {
            let text = blocks(of: cell).joined(separator: "<br>")
                .replacingOccurrences(of: "\\\n", with: "<br>")
                .replacingOccurrences(of: "\n", with: "<br>")
                .replacingOccurrences(of: "|", with: "\\|")
            return text.isEmpty ? " " : text
        }
        func line(_ cells: [String]) -> String {
            "| " + (cells + Array(repeating: " ", count: max(0, width - cells.count))).joined(separator: " | ") + " |"
        }
        var lines = [line(rows[0].map(cellText)), line(Array(repeating: "---", count: width))]
        for row in rows.dropFirst() { lines.append(line(row.map(cellText))) }
        return caption + [lines.joined(separator: "\n")]
    }

    // MARK: Inline

    private func inline(_ children: [HTMLNode.Child]) -> String {
        var out = ""
        for child in children {
            switch child {
            case .text(let text):
                out += EpubMarkdown.escapeText(Self.collapse(text))
            case .element(let element):
                if isHidden(element) { continue }
                out += inlineElement(element)
            }
        }
        return out
    }

    private func inlineElement(_ element: HTMLNode) -> String {
        // A note reference needs no anchor: the footnote links back by itself.
        let anchor = refLabels[ObjectIdentifier(element)] == nil ? anchorTag(anchorID(element)) : ""
        switch element.localName {
        case "br":
            return anchor + String(Self.lineBreak)
        case "em", "i", "cite", "var", "dfn":
            return anchor + emphasis(inline(element.children), marker: "*", tag: "em", plain: element.flatText)
        case "strong", "b":
            return anchor + emphasis(inline(element.children), marker: "**", tag: "strong", plain: element.flatText)
        case "s", "strike", "del":
            return anchor + emphasis(inline(element.children), marker: "~~", tag: "del", plain: element.flatText)
        case "code", "kbd", "samp", "tt":
            return anchor + codeSpan(element.text)
        case "a":
            return anchor + link(element)
        case "img":
            return anchor + image(element.attr("src"), alt: element.attr("alt") ?? "")
        case "image":
            return anchor + image(element.attr("xlink:href") ?? element.attr("href"), alt: "")
        case "svg":
            // Drawings are dropped; the images in them (often a cover) are kept.
            let title = element.first(named: "title")?.flatText ?? ""
            return anchor + element.all(named: "image").map { image($0.attr("xlink:href") ?? $0.attr("href"), alt: title) }.joined()
        case "sup", "sub":
            let inner = inline(element.children)
            // A note reference in superscript: the footnote marker is superscript already.
            if element.first(where: { refLabels[ObjectIdentifier($0)] != nil }) != nil || refLabels[ObjectIdentifier(element)] != nil {
                return anchor + inner
            }
            guard !inner.trimmingCharacters(in: .whitespaces).isEmpty else { return anchor + inner }
            return anchor + "<\(element.localName)>" + inner + "</\(element.localName)>"
        case "q":
            return anchor + "“" + inline(element.children) + "”"
        case "math":
            let text = element.attr("alttext") ?? element.flatText
            return anchor + EpubMarkdown.escapeText(Self.collapse(text))
        case "wbr":
            return anchor
        default:
            return anchor + inline(element.children)
        }
    }

    private func link(_ element: HTMLNode) -> String {
        if let label = refLabels[ObjectIdentifier(element)] { return "[^\(label)]" }
        let inner = inline(element.children)
        guard let raw = element.attr("href")?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              !inner.trimmingCharacters(in: .whitespaces).isEmpty,
              !raw.lowercased().hasPrefix("javascript:") else { return inner }
        // Hard breaks inside link text would end up inside the brackets: keep them as spaces.
        let text = inner.replacingOccurrences(of: String(Self.lineBreak), with: " ")
        return "[\(text)](<\(Self.urlEscape(raw))>)"
    }

    private func image(_ source: String?, alt: String) -> String {
        guard let source = source?.trimmingCharacters(in: .whitespacesAndNewlines), !source.isEmpty else { return "" }
        return "![\(EpubMarkdown.escapeText(Self.collapse(alt)).trimmingCharacters(in: .whitespaces))](<\(Self.urlEscape(source))>)"
    }

    private func codeSpan(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard !flat.isEmpty else { return "" }
        let fence = String(repeating: "`", count: Self.longestRun(of: "`", in: flat) + 1)
        let pad = flat.hasPrefix("`") || flat.hasSuffix("`") ? " " : ""
        return fence + pad + flat + pad + fence
    }

    /// `*text*`, with spaces moved outside the markers. When the text starts or ends with
    /// punctuation, Markdown's rules may not see the markers as emphasis: HTML tags always work.
    private func emphasis(_ inner: String, marker: String, tag: String, plain: String) -> String {
        let core = inner.trimmingCharacters(in: CharacterSet(charactersIn: " " + String(Self.lineBreak)))
        guard !core.isEmpty else { return inner }
        let lead = String(inner.prefix { $0 == " " || $0 == Self.lineBreak })
        let trail = String(inner.reversed().prefix { $0 == " " || $0 == Self.lineBreak }.reversed())
        let text = plain.trimmingCharacters(in: .whitespacesAndNewlines)
        let edgy = [text.first, text.last].contains { c in c.map { $0.isPunctuation || $0.isSymbol } ?? false }
        if edgy || core.hasPrefix("<") { return lead + "<\(tag)>" + core + "</\(tag)>" + trail }
        return lead + marker + core + marker + trail
    }

    // MARK: Text

    /// Inline Markdown made into a paragraph: line breaks become hard breaks, and lines that would
    /// start a heading, list, quote or rule are escaped.
    private func paragraph(_ text: String) -> String {
        let lines = text.split(separator: Self.lineBreak, omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map(Self.escapeLineStart)
        return lines.joined(separator: "\\\n")
    }

    private func oneLine(_ text: String) -> String {
        var out = text.replacingOccurrences(of: String(Self.lineBreak), with: " ")
            .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        if out.hasSuffix("#") { out = String(out.dropLast()) + "\\#" }
        return out
    }

    private func rawText(_ node: HTMLNode) -> String {
        var out = ""
        for child in node.children {
            switch child {
            case .text(let text): out += text
            case .element(let element):
                if element.localName == "br" { out += "\n" } else if !isHidden(element) { out += rawText(element) }
            }
        }
        return out
    }

    /// Runs of spaces, tabs and newlines as one space (no-break spaces stay); soft hyphens go, so
    /// search and highlights see whole words.
    static func collapse(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        var space = false
        for c in text {
            if c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\u{0C}" || c == "\r\n" {
                if !space { out.append(" ") }
                space = true
            } else if c != "\u{00AD}" {
                out.append(c)
                space = false
            }
        }
        return out
    }

    static func escapeLineStart(_ line: String) -> String {
        guard let first = line.first else { return line }
        if "#>+-=|".contains(first) { return "\\" + line }
        if first.isNumber, let marker = line.range(of: #"^\d{1,9}(?=[.)])"#, options: .regularExpression) {
            var out = line
            out.insert("\\", at: marker.upperBound)
            return out
        }
        return line
    }

    static func longestRun(of character: Character, in text: String) -> Int {
        var longest = 0, current = 0
        for c in text {
            current = c == character ? current + 1 : 0
            longest = max(longest, current)
        }
        return longest
    }

    static func urlEscape(_ url: String) -> String {
        url.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E")
            .replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
    }

    static func htmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func attributeEscape(_ text: String) -> String {
        htmlEscape(text).replacingOccurrences(of: "\"", with: "&quot;")
    }
}
