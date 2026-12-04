import Foundation

/// AnnotationExport (Markdown + JSON), MarkdownOutline and FrontMatter.
@MainActor func runExportTests() {

    let src = """
    ---
    title: "Front Title"
    tags: [a]
    ---
    # Top **bold** title #

    Intro para.

    ```
    # not a heading
    ```

    Setext Two
    ----------

    - list item
    ---

    ## [Linked](x.md) and `code` and [[Page|Wiki]]

        # indented code

    #tag line
    ### Third _em_ ###
    """
    let hs = MarkdownOutline.headings(in: src)
    check(hs.map(\.text) == ["Top bold title", "Setext Two", "Linked and code and Wiki", "Third em"], "heading texts")
    check(hs.map(\.line) == [4, 12, 18, 23], "heading lines \(hs.map(\.line))")
    check(MarkdownOutline.title(in: src) == "Front Title", "front matter title")
    check(MarkdownOutline.title(in: "Para\n\n# H1 here\n") == "H1 here", "h1 title")
    check(MarkdownOutline.heading(before: 15, in: hs)?.text == "Setext Two", "heading before")
    check(MarkdownOutline.heading(before: 2, in: hs) == nil, "no heading before")
    check(AnnotationExport.escapeLine("1. not a list *x*") == "1\\. not a list \\*x\\*", "escape ordered \(AnnotationExport.escapeLine("1. not a list *x*"))")
    check(AnnotationExport.escapeLine("# hi") == "\\# hi", "escape hash")

    let d0 = Date(timeIntervalSince1970: 1_796_000_000)
    func item(_ q: String, _ line: Int, _ h: String?, note: String = "", color: String = "yellow", edited: Bool = false) -> AnnotationExport.Item {
        .init(id: UUID(), kind: "highlight", color: color, quote: q, prefix: "pre", suffix: "suf", line: line, heading: h, note: note, createdAt: d0, modifiedAt: edited ? d0.addingTimeInterval(86400*2) : d0)
    }
    let export = AnnotationExport(exportedAt: d0, app: .init(name: "Margarine", version: "1.0 (1)"), scope: .folder,
        folder: .init(id: UUID(), name: "Welcome to Margarine"),
        documents: [
            .init(path: "03 Highlights and notes.md", title: "Highlights and notes", annotations: [
                item("Before any heading", 1, nil),
                item("the best time to mark a passage", 12, "Highlights and notes", note: "So true.\nSecond line.", color: "pink"),
                item("another one", 14, "Highlights and notes", edited: true),
                item("1. finds *the* passage", 30, "How highlights stay put", color: "green"),
            ]),
            .init(path: "sub/Other (draft).md", title: "Other", annotations: [item("multi\nline quote", 3, "Sec")]),
        ])
    let md = export.markdown(locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "Asia/Singapore")!)
    check(md.contains("## Highlights and notes\n\n[03 Highlights and notes.md](<03 Highlights and notes.md>)"), "doc heading + link")
    check(md.contains("### How highlights stay put"), "section heading")
    check(md.contains("> 1\\. finds \\*the\\* passage"), "escaped quote")
    check(md.contains("> multi  \n> line quote\n"), "multiline quote")
    check(md.contains("**Note:** So true.  \nSecond line."), "note")
    check(md.contains("edited"), "edited marker")
    check(md.contains("5 highlights (1 with a note) across 2 documents"), "summary")
    check(export.suggestedFileName == "Welcome to Margarine – Annotations", "file name")

    let data = try! export.json()
    let back = try! AnnotationExport.decode(data)
    check(back == export, "json round trip")
    let s = String(decoding: data, as: UTF8.self)
    check(s.contains("\"format\" : \"com.zhizhengyeo.margarine.annotations\""), "format id")
    check(s.contains("\"createdAt\" : \"2026-"), "iso dates")

    var docExport = export; docExport.scope = .document; docExport.documents = [export.documents[0]]
    let md2 = docExport.markdown(locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "Asia/Singapore")!)
    check(md2.hasPrefix("# Highlights and notes\n\n4 highlights (1 with a note) from [03 Highlights and notes.md](<03 Highlights and notes.md>) in *Welcome to Margarine*."), "doc scope header:\n\(md2.prefix(200))")
    check(md2.contains("\n## How highlights stay put"), "doc scope section level")
    check(docExport.suggestedFileName == "Highlights and notes – Annotations", "doc file name")
    var bm = item("Opening words of a block", 40, "Sec", note: "Come back here")
    bm.kind = "bookmark"
    var withBookmark = export
    withBookmark.documents[1].annotations.append(bm)
    let md3 = withBookmark.markdown(locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "Asia/Singapore")!)
    check(md3.contains("5 highlights (1 with a note) and 1 bookmark across 2 documents"), "bookmark summary")
    check(md3.contains("*Bookmark · ") && md3.contains("**Label:** Come back here"), "bookmark item")
    var onlyBookmarks = withBookmark; onlyBookmarks.documents = [.init(path: "a.md", title: "A", annotations: [bm])]
    check(onlyBookmarks.markdown().contains("1 bookmark across 1 document"), "bookmarks only summary")

    // front matter summary + byline in exports
    let fm = """
    ---
    title: 'It''s a title'
    author:
      - Ada Lovelace
      - email: g@x.org
        name: Grace Hopper
    date: 2024-05-01 # first draft
    tags: [a, b]
    ---
    Body
    """
    let sum = FrontMatter.summary(in: fm)
    check(sum?.title == "It's a title", "fm title \(String(describing: sum?.title))")
    check(sum?.authors == ["Ada Lovelace", "Grace Hopper"], "fm authors \(String(describing: sum?.authors))")
    check(sum?.date == "2024-05-01", "fm date")
    check(FrontMatter.summary(in: "---\nauthors: Ann, Bob and Cy\n---\n")?.authors == ["Ann", "Bob", "Cy"], "fm author string")
    check(FrontMatter.summary(in: "---\nauthor:\n  name: Solo\n---\n")?.authors == ["Solo"], "fm nested author")
    check(FrontMatter.summary(in: "+++\ntitle = \"Hugo\"\ndate = 2023-02-03T10:00:00Z\n+++\n")?.title == "Hugo", "toml title")
    check(FrontMatter.summary(in: "No front matter") == nil, "no fm")
    check(MarkdownOutline.title(in: fm) == "It's a title", "outline uses fm title")
    var withByline = onlyBookmarks
    withByline.scope = .document
    withByline.documents[0].authors = ["Ada Lovelace", "Grace Hopper"]
    withByline.documents[0].date = "2024-05-01"
    let md4 = withByline.markdown(locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "UTC")!)
    check(md4.contains("*By Ada Lovelace and Grace Hopper · 1 May 2024*"), "byline in export: \(md4)")
    let json4 = String(decoding: try! withByline.json(), as: UTF8.self)
    check(json4.contains("\"authors\" : [") && json4.contains("\"date\" : \"2024-05-01\""), "json authors/date")
    check(!String(decoding: try! onlyBookmarks.json(), as: UTF8.self).contains("\"authors\""), "json omits missing authors")


}
