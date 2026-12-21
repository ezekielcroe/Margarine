import Foundation

/// The Contents panel's data: a book's own table of contents (nesting and anchors kept), chapters
/// split across files, Markdown folders with their headings, and which entry is being read.
@MainActor func runContentsTests() {
    // An EPUB 3 book whose files don't match its chapters: an unlisted cover, a part heading with no
    // link, a chapter split across two files, and two chapters sharing one file.
    let opf = """
        <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Split Book</dc:title><dc:creator>A. Writer</dc:creator></metadata>
        <manifest>
        <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
        <item id="cover" href="cover.xhtml" media-type="application/xhtml+xml"/>
        <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
        <item id="c2a" href="ch2a.xhtml" media-type="application/xhtml+xml"/>
        <item id="c2b" href="ch2b.xhtml" media-type="application/xhtml+xml"/>
        <item id="c34" href="ch34.xhtml" media-type="application/xhtml+xml"/>
        </manifest>
        <spine><itemref idref="cover"/><itemref idref="c1"/><itemref idref="c2a"/><itemref idref="c2b"/><itemref idref="c34"/></spine></package>
        """
    let nav = """
        <html xmlns:epub="http://www.idpf.org/2007/ops"><body>
        <nav epub:type="landmarks"><ol><li><a href="cover.xhtml">Cover</a></li></ol></nav>
        <nav epub:type="toc"><h1>Contents</h1><ol>
          <li><span>Part One</span><ol>
            <li><a href="ch1.xhtml">Chapter
              One</a><ol><li><a href="ch1.xhtml#s2">A Section</a></li></ol></li>
            <li><a href="ch2a.xhtml">Chapter Two</a></li>
          </ol></li>
          <li><a href="ch34.xhtml#c3">Chapter Three</a></li>
          <li><a href="ch34.xhtml#c4">Chapter Four</a></li>
          <li><a href="https://example.com">Elsewhere</a></li>
        </ol></nav></body></html>
        """
    let files: [(String, String)] = [
        ("mimetype", "application/epub+zip"),
        ("META-INF/container.xml", "<container><rootfiles><rootfile full-path=\"OPS/package.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>"),
        ("OPS/package.opf", opf),
        ("OPS/nav.xhtml", nav),
        ("OPS/cover.xhtml", "<html><body><img src=\"c.jpg\" alt=\"\"/></body></html>"),
        ("OPS/ch1.xhtml", "<html><body><h1>Chapter One</h1><p>a</p><h2 id=\"s2\">A Section</h2><p>b</p></body></html>"),
        ("OPS/ch2a.xhtml", "<html><body><h1>Chapter Two</h1><p>c</p></body></html>"),
        ("OPS/ch2b.xhtml", "<html><body><p>d</p></body></html>"),
        ("OPS/ch34.xhtml", "<html><body><h1 id=\"c3\">Chapter Three</h1><p>e</p><h1 id=\"c4\">Chapter Four</h1><p>f</p></body></html>"),
    ]
    do {
        let book = try EpubBook(data: storedZip(files))
        let toc = book.outline.toc
        check(toc.map(\.title) == ["Part One", "Chapter Three", "Chapter Four"],
              "top level of the contents, links outside the book left out: \(toc.map(\.title))")
        check(toc.first?.entry == "OPS/ch1.xhtml" && toc.first?.fragment == nil,
              "a part with no link of its own goes to its first chapter: \(String(describing: toc.first))")
        check(toc.first?.children.map(\.title) == ["Chapter One", "Chapter Two"], "nesting kept, label whitespace tidied")
        check(toc.first?.children.first?.children.first.map { ($0.entry, $0.fragment) } ?? ("", nil) == ("OPS/ch1.xhtml", "s2"),
              "a section keeps its anchor")
        check(toc.dropFirst().map(\.fragment) == ["c3", "c4"], "two chapters in one file each keep their anchor")
        check(book.outline.chapters.map(\.title) == ["Cover", "Chapter One", "Chapter Two", "Chapter Two (continued)", "Chapter Three"],
              "file titles: the first entry linking into each (a part only borrows its chapter's link), else the fallback: \(book.outline.chapters.map(\.title))")
        let targets = book.linkTargets()
        check(targets.contains("OPS/ch34.xhtml#c4") && targets.contains("OPS/ch1.xhtml#s2"),
              "the contents' anchors are link targets, so the chapters keep those ids: \(targets.sorted())")

        // As the panel lists it, for a book in a folder.
        let nodes = Contents.book(book.outline, prefix: "Books/Split.epub/")
        check(nodes.map(\.title) == ["Cover", "Part One", "Chapter Three", "Chapter Four"],
              "the unlisted cover gets one entry at the start: \(nodes.map(\.title))")
        check(nodes.first?.path == "Books/Split.epub/OPS/cover.xhtml", "entries open documents of the folder")
        check(Set(Contents.flatten(nodes).map(\.id)).count == Contents.flatten(nodes).count, "ids are unique")
        check(!Contents.flatten(nodes).contains { $0.path == "Books/Split.epub/OPS/ch2b.xhtml" },
              "the second file of a split chapter isn't an entry of its own")

        let documents = book.outline.chapters.map { "Books/Split.epub/" + $0.entry }
        let flat = Contents.flatten(nodes)
        func id(_ title: String) -> String? { flat.first { $0.title == title }?.id }
        check(Contents.currentID(in: nodes, documents: documents, path: "Books/Split.epub/OPS/ch2b.xhtml", heading: nil) == id("Chapter Two"),
              "reading the rest of a split chapter marks the chapter")
        check(Contents.currentID(in: nodes, documents: documents, path: "Books/Split.epub/OPS/ch34.xhtml", heading: "Chapter Four") == id("Chapter Four"),
              "in a file holding two chapters, the heading being read picks the entry")
        check(Contents.currentID(in: nodes, documents: documents, path: "Books/Split.epub/OPS/ch34.xhtml", heading: "Something else") == id("Chapter Three"),
              "else the file's first entry")
        check(Contents.lineage(of: id("A Section") ?? "", in: nodes).count == 3, "part > chapter > section")
    } catch {
        check(false, "the split book parses: \(error)")
    }

    // EPUB 2: nested navPoints.
    do {
        let ncxBook: [(String, String)] = [
            ("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", "<container><rootfiles><rootfile full-path=\"book.opf\"/></rootfiles></container>"),
            ("book.opf", """
                <package><metadata><dc:title>N</dc:title></metadata><manifest>
                <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
                <item id="a" href="a.html" media-type="application/xhtml+xml"/></manifest>
                <spine toc="ncx"><itemref idref="a"/></spine></package>
                """),
            ("toc.ncx", """
                <ncx><navMap><navPoint><navLabel><text>Outer</text></navLabel><content src="a.html"/>
                <navPoint><navLabel><text>Inner</text></navLabel><content src="a.html#in"/></navPoint></navPoint></navMap></ncx>
                """),
            ("a.html", "<html><body><p>x</p></body></html>"),
        ]
        let book = try EpubBook(data: storedZip(ncxBook))
        check(book.outline.toc.map(\.title) == ["Outer"] && book.outline.toc.first?.children.first?.fragment == "in",
              "NCX nesting and anchors: \(book.outline.toc)")
    } catch {
        check(false, "the NCX book parses: \(error)")
    }

    // A book with no contents: each file is a chapter, as before.
    let bare = EpubBook.Outline(title: "B", authors: [], language: nil,
                                chapters: [.init(entry: "a.xhtml", title: "A"), .init(entry: "b.xhtml", title: "B")])
    check(Contents.book(bare, prefix: "").map(\.title) == ["A", "B"], "no contents: one entry per file")

    // A Markdown folder: subfolders are parts, files chapters, headings sections.
    let docNodes = [
        DocNode(id: "intro.md", name: "intro.md", isFolder: false),
        DocNode(id: "Part 1", name: "Part 1", isFolder: true, children: [
            DocNode(id: "Part 1/01 Start.md", name: "01 Start.md", isFolder: false),
        ]),
        DocNode(id: "Empty", name: "Empty", isFolder: true, children: []),
    ]
    let folder = Contents.build(nodes: docNodes, books: [:], isBook: false)
    check(folder.map(\.kind) == [.chapter, .part], "files and parts; empty folders dropped: \(folder.map(\.title))")
    check(folder.last?.children.first?.title == "Start" && folder.last?.children.first?.path == "Part 1/01 Start.md",
          "a file is a chapter titled by its name")

    for (name, shown) in [("01 Setup", "Setup"), ("2. Setup", "Setup"), ("03_Setup", "Setup"), ("04 - Setup", "Setup"),
                          ("2024", "2024"), ("3D models", "3D models"), ("Setup", "Setup"), ("12 ", "12 ")] {
        check(Contents.displayName(name) == shown, "display name of “\(name)”: \(Contents.displayName(name))")
    }

    let headings: [MarkdownOutline.Heading] = [
        .init(line: 0, level: 1, text: "Start"),
        .init(line: 4, level: 2, text: "Setup"),
        .init(line: 9, level: 3, text: "Details"),
        .init(line: 12, level: 4, text: "Too deep"),
        .init(line: 20, level: 2, text: "Next"),
    ]
    let sections = Contents.sections(headings, path: "a.md")
    check(sections.map(\.title) == ["Setup", "Next"], "the title heading goes; the next level leads: \(sections.map(\.title))")
    check(sections.first?.children.map(\.title) == ["Details"] && sections.first?.children.first?.line == 9,
          "one level nested under it, deeper ones left out")
    check(Contents.sections([.init(line: 0, level: 1, text: "A"), .init(line: 5, level: 1, text: "B")], path: "a.md").map(\.title) == ["A", "B"],
          "several top-level headings are all sections")
    check(Contents.sections([], path: "a.md").isEmpty, "no headings, no sections")
}
