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
    check(md2.hasPrefix("---\ntitle: \"Highlights and notes\"\nsource: \"03 Highlights and notes.md\"\nfolder: \"Welcome to Margarine\"\n"), "front matter:\n\(md2.prefix(200))")
    check(md2.contains("---\n\n# Highlights and notes\n\n4 highlights (1 with a note) from [03 Highlights and notes.md](<03 Highlights and notes.md>) in *Welcome to Margarine*."), "doc scope header:\n\(md2.prefix(300))")
    let bare = docExport.markdown(options: .init(links: false, frontMatter: false))
    check(bare.hasPrefix("# Highlights and notes"), "no front matter when off")
    check(!bare.contains("margarine://"), "no links when off")
    check(md2.contains("[Open](<margarine://open?folder="), "entry links back")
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



    runExportV2Tests()
}

@MainActor func runExportV2Tests() {
    let d0 = Date(timeIntervalSince1970: 1_796_000_000)
    let folderID = UUID()
    func item(_ q: String, _ line: Int, kind: String = "highlight", color: String = "yellow", note: String = "",
              tags: [String]? = nil, para: Int? = nil, day: Double = 0) -> AnnotationExport.Item {
        .init(id: UUID(), kind: kind, color: color, quote: q, prefix: "p", suffix: "s", line: line, heading: "H",
              note: note, createdAt: d0.addingTimeInterval(day * 86400), modifiedAt: d0.addingTimeInterval(day * 86400),
              tags: tags, paragraph: para)
    }
    let items = [
        item("first passage", 3, tags: ["theme", "ch1"], para: 2),
        item("Opening words of the page", 5, kind: "bookmark", note: "Come back here", para: 4, day: 1),
        item("second passage", 9, tags: ["theme"], day: 2),
    ]
    let export = AnnotationExport(exportedAt: d0, app: .init(name: "Margarine", version: "2.0 (5)"), scope: .document,
                                  folder: .init(id: folderID, name: "Notes \"Q\""),
                                  documents: [.init(path: "a b.md", title: "A", annotations: items)])
    let gb = Locale(identifier: "en_GB"), utc = TimeZone(identifier: "UTC")!
    let md = export.markdown(locale: gb, timeZone: utc)
    check(md.contains("folder: \"Notes \\\"Q\\\"\""), "yaml escapes quotes:\n\(md.prefix(200))")
    check(md.contains("2 highlights and 1 bookmark from"), "summary counts: \(md)")
    check(md.contains("*¶2 · Yellow highlight · #theme #ch1 · "), "paragraph and tags in meta")
    check(md.contains("> Opening words of the page\n\n*¶4 · Bookmark · ") && md.contains("**Label:** Come back here"), "bookmark entry:\n\(md)")
    let byTag = export.markdown(locale: gb, timeZone: utc, options: .init(grouping: .tag, links: false))
    check(byTag.contains("## #ch1\n\n> first passage"), "tag section")
    check(byTag.components(separatedBy: "> first passage").count == 3, "item under each of its tags")
    check(byTag.contains("## Untagged\n\n> Opening words of the page"), "untagged section")
    let byDate = export.markdown(locale: gb, timeZone: utc, options: .init(grouping: .date, links: false))
    check(byDate.contains("## 30 Nov 2026") && byDate.contains("## 2 Dec 2026"), "date sections: \(byDate)")

    // Web Annotation out and back in
    let w3c = try! export.webAnnotations()
    let text = String(decoding: w3c, as: UTF8.self)
    check(text.contains("\"type\" : \"AnnotationCollection\"") && text.contains("TextQuoteSelector"), "w3c shape")
    check(text.contains("\"purpose\" : \"tagging\""), "w3c tags")
    let back = try! AnnotationExport.importItems(from: w3c)
    check(back.count == 3, "w3c import count")
    check(back.map(\.item.id) == items.map(\.id), "w3c ids kept")
    check(back[1].item.kind == "bookmark" && back[1].item.note == "Come back here", "w3c bookmark label kept")
    check(back[0].item.tags == ["theme", "ch1"] && back[0].item.line == 3 && back[0].path == "a b.md", "w3c tags, line, path")
    // Own JSON in, including version 1 files without the new fields
    let own = try! AnnotationExport.importItems(from: try! export.json())
    check(own.map(\.item) == items, "own json import")
    var v1 = String(decoding: try! export.json(), as: UTF8.self)
    v1 = v1.replacingOccurrences(of: "\"version\" : 2", with: "\"version\" : 1")
    check((try? AnnotationExport.importItems(from: Data(v1.utf8)))?.count == 3, "v1 import")
    check((try? AnnotationExport.importItems(from: Data("{\"hello\": 1}".utf8))) == nil, "rejects other json")
    // Pinned notes (a short-lived kind) come back as labelled bookmarks
    var old = String(decoding: try! export.json(), as: UTF8.self)
    old = old.replacingOccurrences(of: "\"kind\" : \"bookmark\"", with: "\"kind\" : \"note\"")
        .replacingOccurrences(of: "\"color\" : \"yellow\",\n          \"createdAt\"", with: "\"color\" : \"question\",\n          \"createdAt\"")
    let retired = try! AnnotationExport.importItems(from: Data(old.utf8))
    check(old.contains("\"kind\" : \"note\"") && old.contains("\"question\"") && retired[1].item.kind == "bookmark" && retired[1].item.color == "yellow"
          && retired[1].item.note == "Come back here", "pinned note imports as bookmark")
    let hypothesis = Data(#"{"type":"Annotation","motivation":"commenting","target":{"source":"a.md","selector":[{"type":"TextQuoteSelector","exact":"words"}]},"body":{"type":"TextualBody","value":"A comment","purpose":"commenting"}}"#.utf8)
    let comment = try! AnnotationExport.importItems(from: hypothesis)
    check(comment.first?.item.kind == "highlight" && comment.first?.item.note == "A comment", "commenting imports as highlight with note")

    // Deep links
    let link = DeepLink(folderID: folderID, folderName: "My Notes + Ideas", path: "sub/a b&c.md", line: 41, annotationID: items[0].id)
    check(DeepLink(url: link.url) == link, "deep link round trip: \(link.url)")
    check(link.url.absoluteString.contains("line=42"), "1-based line in link")
    check(DeepLink(url: URL(string: "margarine://app/reader.html")!) == nil, "page URLs aren't links")
    check(DeepLink(url: URL(string: "margarine://open?path=x.md")!)?.path == "x.md", "minimal link")

    // Folder search
    let doc = FolderSearch.document(path: "n.md", title: "N", text: """
    ---
    title: Café notes
    ---
    # The **Café** chapter

    Visiting the café at noon, we talked.
    - A list item about Café culture
    ```
    café in code
    ```
    Another line with words noon and visiting apart.
    """)
    let r = FolderSearch.search("cafe", in: [doc])
    check(r.count == 4 && !r.allWords, "accent-insensitive hits, front matter skipped: \(r.groups.first?.hits.map(\.snippet) ?? [])")
    check(r.groups.first?.hits.first?.snippet == "The Café chapter", "markup stripped from snippet")
    check(r.groups.first?.hits[1].heading == "The Café chapter", "hit heading")
    let hit = r.groups.first!.hits[1]
    check(hit.match.map { String(hit.snippet[$0]) } == "café", "match range")
    let words = FolderSearch.search("noon visiting", in: [doc])
    check(words.allWords && words.count == 2, "all-words fallback: \(words.count)")
    check(FolderSearch.search("nothing like this", in: [doc]).count == 0, "no hits")
    check(FolderSearch.stripBlockMarkers("Footnotes work too.[^1]") == "Footnotes work too.", "footnote ref stripped")
    check(FolderSearch.stripBlockMarkers("[^note]: The note text") == "The note text", "footnote definition stripped")
    let (snip, range) = FolderSearch.excerpt(String(repeating: "word ", count: 40) + "TARGET" + String(repeating: " more", count: 40), start: 200, length: 6)
    check(snip.hasPrefix("…") && snip.hasSuffix("…") && String(snip[range]) == "TARGET", "excerpt trims: \(snip)")
}
