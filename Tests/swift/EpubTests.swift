import Foundation

/// EPUB books: the ZIP reader, the package parser, the chapter → Markdown converter, books in a
/// folder's tree, and how document paths reach into a book.
@MainActor func runEpubTests() {
    let sampleURL = URL(fileURLWithPath: "Margarine/Samples/Sample__05 Books__Reading Books in Margarine.epub")
    guard let sampleData = try? Data(contentsOf: sampleURL) else {
        check(false, "the sample book is missing: run Tests/epub/make-sample.py")
        return
    }

    // The ZIP reader on a real (deflated) archive.
    do {
        let zip = try ZipArchive(data: sampleData)
        check(zip.paths.first == "mimetype", "archive order: \(zip.paths)")
        check(try zip.readText("mimetype") == "application/epub+zip", "a stored entry")
        check(try zip.readText("OEBPS/text/ch1.xhtml").contains("Books on the Shelf"), "a deflated entry")
        check(try zip.readText("oebps/TEXT/ch1.xhtml").contains("Books on the Shelf"), "paths match ignoring case as a fallback")
        check((try? zip.read("OEBPS/nothing.xhtml")) == nil, "a missing entry throws")
    } catch {
        check(false, "the sample book opens as a ZIP: \(error)")
    }
    check((try? ZipArchive(data: Data("not a zip at all, just some text".utf8))) == nil, "text isn't a ZIP")

    // The package: title, author, chapters in order with titles from the nav document.
    do {
        let book = try EpubBook(data: sampleData)
        check(book.outline.title == "Reading Books in Margarine", "book title: \(book.outline.title)")
        check(book.outline.authors == ["The Margarine Team"], "authors: \(book.outline.authors)")
        check(book.outline.language == "en", "language")
        check(book.outline.chapters.map(\.entry) == ["OEBPS/text/ch1.xhtml", "OEBPS/text/ch2.xhtml", "OEBPS/text/ch3.xhtml"],
              "spine order: \(book.outline.chapters.map(\.entry))")
        check(book.outline.chapters.map(\.title) == ["Books on the Shelf", "What Comes Along", "What Stays Behind"],
              "chapter titles from the nav: \(book.outline.chapters.map(\.title))")
        let targets = book.linkTargets()
        check(targets.contains("OEBPS/text/ch2.xhtml#footnotes") && targets.contains("OEBPS/text/ch1.xhtml#n1"),
              "link targets across chapters: \(targets.sorted())")
    } catch {
        check(false, "the sample book parses: \(error)")
    }

    // Chapters as Markdown (through the cache, as the reader gets them).
    let ch1 = (try? EpubCache.shared.markdown(for: "OEBPS/text/ch1.xhtml", in: sampleURL)) ?? ""
    check(ch1.hasPrefix("# Books on the Shelf\n\n"), "chapter heading first:\n\(ch1)")
    check(ch1.contains("![A shelf of books](<../images/shelf.svg>)"), "images keep their relative path:\n\(ch1)")
    check(ch1.contains("folder’s files as a *folder of its own*: open it"), "entities decoded, emphasis, whitespace collapsed:\n\(ch1)")
    check(ch1.contains("annotate.[^1]") && ch1.contains("[^1]: Highlights and notes in a book are exported"),
          "an EPUB 3 footnote becomes a Markdown footnote:\n\(ch1)")
    check(ch1.components(separatedBy: "Highlights and notes in a book").count == 2, "the note leaves the text")
    check(ch1.contains("**Add Folder**"), "bold")
    check(ch1.contains("[how notes are shown](<ch2.xhtml#footnotes>)"), "links keep their href:\n\(ch1)")

    let ch2 = (try? EpubCache.shared.markdown(for: "OEBPS/text/ch2.xhtml", in: sampleURL)) ?? ""
    check(ch2.contains("## <a id=\"footnotes\"></a>Notes"), "a heading another chapter links to gets an anchor:\n\(ch2)")
    check(ch2.contains("- Headings, paragraphs, *emphasis* and **bold**\n- Lists, quotes and tables\n"), "a tight list:\n\(ch2)")
    check(ch2.contains("> A book you can annotate is a book you can argue with."), "a quote")
    check(ch2.contains("| In the book | In Margarine |\n| --- | --- |\n| Chapter | Page in the file list |"), "a table:\n\(ch2)")
    check(ch2.contains("read the note.[^2]"),
          "a numbered note in superscript becomes a footnote:\n\(ch2)")
    check(ch2.contains("[^2]: This one is an older style of note"), "the note's own number and back link go:\n\(ch2)")
    check(!ch2.contains("r2") && !ch2.contains("id=\"n2\""), "no leftovers of the note's links:\n\(ch2)")

    let ch3 = (try? EpubCache.shared.markdown(for: "OEBPS/text/ch3.xhtml", in: sampleURL)) ?? ""
    check(ch3.contains("1. <strong>Copy-protected books.</strong> Books with DRM"),
          "bold ending in punctuation uses HTML, which always works:\n\(ch3)")
    check(ch3.contains("\n2. **Fixed-layout books**, such as"), "ordered list numbering:\n\(ch3)")
    check((try? EpubCache.shared.data(for: "OEBPS/images/shelf.svg", in: sampleURL)).map { String(decoding: $0, as: UTF8.self) }?.hasPrefix("<?xml") == true,
          "images are served from the book")

    // The converter on its own.
    func md(_ body: String, targets: Set<String> = []) -> String {
        EpubMarkdown.convert("<html><body>\(body)</body></html>", entry: "t.xhtml", targets: targets)
    }
    check(md("<p>*not* [a] $5 &lt;b&gt; snake_case _x_ a~~b &amp; &copy;</p>") == "\\*not\\* \\[a\\] \\$5 &lt;b> snake_case \\_x\\_ a\\~\\~b & ©\n",
          "text is escaped: \(md("<p>*not* [a] $5 &lt;b&gt; snake_case _x_ a~~b &amp; &copy;</p>"))")
    check(md("<p>&unknown; &amp;nbsp;</p>") == "&amp;unknown; &amp;nbsp;\n", "unknown entities show as written")
    check(md("<p>1. Not a list</p><p># Not a heading</p><p>- Not an item</p>") == "1\\. Not a list\n\n\\# Not a heading\n\n\\- Not an item\n",
          "line starts that would be Markdown are escaped")
    check(md("<p>one<br/>two<br/></p>") == "one\\\ntwo\n", "line breaks are hard breaks; a trailing one goes")
    check(md("<pre>let x = 1\n  y()</pre>") == "```\nlet x = 1\n  y()\n```\n", "preformatted text is a code block")
    check(md("<ul><li>a<ul><li>b</li></ul></li><li>c</li></ul>") == "- a\n  - b\n- c\n", "nested lists")
    check(md("<ol start=\"3\"><li><p>x</p><p>y</p></li><li>z</li></ol>") == "3. x\n\n   y\n\n4. z\n", "loose ordered list with a start")
    check(md("<p>a</p><hr/><p>b</p>") == "a\n\n***\n\nb\n", "a rule is never ---, which could start front matter")
    check(md("<table><tr><td colspan=\"2\">wide &amp; tall</td></tr><tr><td>1</td><td>2</td></tr></table>")
            .contains("<td colspan=\"2\">wide &amp; tall</td>"), "merged cells keep an HTML table")
    check(md("<p><em>Wow!</em> and <em>plain</em></p>") == "<em>Wow!</em> and *plain*\n", "emphasis that Markdown might not see uses HTML")
    check(md("<p><i> spaced </i>out</p>") == "*spaced* out\n",
          "spaces move outside emphasis: \(md("<p><i> spaced </i>out</p>"))")
    check(md("<p>use <code>a`b</code> here</p>") == "use ``a`b`` here\n", "code spans with backticks")
    check(md("<p>H<sub>2</sub>O</p>") == "H<sub>2</sub>O\n", "subscript stays HTML")
    check(md("<p id=\"x\">Here</p><p id=\"y\">Not linked</p>", targets: ["x"]) == "<a id=\"x\"></a>Here\n\nNot linked\n",
          "only ids that links point to get anchors")
    check(md("<div id=\"s\"><ul><li>a</li></ul></div>", targets: ["s"]) == "<div id=\"s\"></div>\n\n- a\n",
          "an anchor before a list is its own block")
    check(md("<script>alert(1)</script><style>p{}</style>") == "*This page has no text.*\n", "scripts and styles are dropped")
    check(md("<p>See<a href=\"http://example.com/a>b\">site</a></p>") == "See[site](<http://example.com/a%3Eb>)\n", "link targets are made safe")
    check(md("<p><svg><image xlink:href=\"../img/cover.jpg\"/></svg></p>") == "![](<../img/cover.jpg>)\n", "an image inside SVG")
    check(md("<p>Text<a href=\"other.xhtml#n1\"><sup>1</sup></a></p>") == "Text[<sup>1</sup>](<other.xhtml#n1>)\n",
          "a note in another file stays a link")
    check(md("<p>Unclosed <b>bold <i>both</p><p>next</p>").contains("next"), "unclosed tags don't swallow what follows")

    // A minimal EPUB 2 book: NCX titles, a non-linear part last, a fallback title, font obfuscation.
    let opf = """
        <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
        <dc:title>Old &amp; Fine</dc:title><dc:creator opf:role="edt">An Editor</dc:creator><dc:creator opf:role="aut">A. Writer</dc:creator>
        </metadata><manifest>
        <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
        <item id="a" href="Text/a%20one.html" media-type="application/xhtml+xml"/>
        <item id="b" href="Text/b.html" media-type="application/xhtml+xml"/>
        <item id="c" href="Text/c.html" media-type="application/xhtml+xml"/>
        <item id="font" href="f.otf" media-type="font/otf"/>
        </manifest><spine toc="ncx"><itemref idref="b" linear="no"/><itemref idref="a"/><itemref idref="c"/><itemref idref="font"/></spine></package>
        """
    let ncx = """
        <ncx><navMap><navPoint id="p1"><navLabel><text>First &amp; Foremost</text></navLabel><content src="Text/a%20one.html#top"/>
        <navPoint id="p2"><navLabel><text>Inner</text></navLabel><content src="Text/a%20one.html#inner"/></navPoint></navPoint>
        <navPoint id="p3"><navLabel><text>Answers</text></navLabel><content src="Text/b.html"/></navPoint></navMap></ncx>
        """
    var files: [(String, String)] = [
        ("mimetype", "application/epub+zip"),
        ("META-INF/container.xml", "<container><rootfiles><rootfile full-path=\"OPS/package.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>"),
        ("OPS/package.opf", opf),
        ("OPS/toc.ncx", ncx),
        ("OPS/Text/a one.html", "<html><body><p>One</p></body></html>"),
        ("OPS/Text/b.html", "<html><body><p>Two</p></body></html>"),
        ("OPS/Text/c.html", "<html><head><title>Old &amp; Fine</title></head><body><h2>The <i>Third</i></h2></body></html>"),
        ("META-INF/encryption.xml", "<encryption><EncryptedData><EncryptionMethod Algorithm=\"http://www.idpf.org/2008/embedding\"/><CipherData><CipherReference URI=\"OPS/f.otf\"/></CipherData></EncryptedData></encryption>"),
    ]
    do {
        let book = try EpubBook(data: storedZip(files))
        check(book.outline.title == "Old & Fine", "EPUB 2 title: \(book.outline.title)")
        check(book.outline.authors == ["A. Writer"], "authors are the creators marked as such: \(book.outline.authors)")
        check(book.outline.chapters.map(\.entry) == ["OPS/Text/a one.html", "OPS/Text/c.html", "OPS/Text/b.html"],
              "linear chapters first, percent-encoded hrefs decoded, fonts left out: \(book.outline.chapters.map(\.entry))")
        check(book.outline.chapters.map(\.title) == ["First & Foremost", "The Third", "Answers"],
              "titles from the NCX, else the first heading: \(book.outline.chapters.map(\.title))")
    } catch {
        check(false, "the EPUB 2 book parses (font obfuscation isn't DRM): \(error)")
    }
    // Covers: how each kind of book names its own.
    func cover(manifest: String = "", metadata: String = "", guide: String = "", extra: [(String, String)] = []) -> String? {
        var variant = files + [("OPS/img/front.jpg", "jpg"), ("OPS/img/a-cover.png", "png")] + extra
        variant[2].1 = opf
            .replacingOccurrences(of: "</manifest>", with: "<item id=\"front\" href=\"img/front.jpg\" media-type=\"image/jpeg\" \(manifest)/></manifest>")
            .replacingOccurrences(of: "</metadata>", with: metadata + "</metadata>")
            .replacingOccurrences(of: "</package>", with: guide + "</package>")
        return (try? EpubBook(data: storedZip(variant)))?.outline.cover
    }
    check(cover() == nil, "a picture that nothing calls a cover isn't one: \(cover() ?? "nil")")
    check(cover(manifest: "properties=\"cover-image\"") == "OPS/img/front.jpg", "EPUB 3's cover-image")
    check(cover(metadata: "<meta name=\"cover\" content=\"front\"/>") == "OPS/img/front.jpg", "EPUB 2's cover meta")
    check(cover(metadata: "<meta name=\"cover\" content=\"gone\"/>") == nil, "a cover id that leads nowhere")
    check(cover(guide: "<guide><reference type=\"cover\" href=\"Text/front.html\"/></guide>",
                extra: [("OPS/Text/front.html", "<html><body><svg><image xlink:href=\"../img/a-cover.png\"/></svg></body></html>")])
          == "OPS/img/a-cover.png", "the picture on the guide's cover page")
    check(cover(manifest: "/><item id=\"x\" href=\"img/a-cover.png\" media-type=\"image/png\"") == "OPS/img/a-cover.png",
          "a picture named like a cover")
    check(cover(manifest: "/><item id=\"cover\" href=\"img/c.svg\" media-type=\"image/svg+xml\"", extra: [("OPS/img/c.svg", "<svg/>")]) == nil,
          "an SVG cover can't be drawn")

    files[files.count - 1].1 = "<encryption><EncryptedData><EncryptionMethod Algorithm=\"http://www.w3.org/2001/04/xmlenc#aes128-cbc\"/></EncryptedData></encryption>"
    do {
        _ = try EpubBook(data: storedZip(files))
        check(false, "a book with encrypted chapters is refused")
    } catch {
        check(error as? EpubBook.EpubError == .drm, "encryption is reported as DRM: \(error)")
    }
    check(EpubBook.resolve("../Images/a%20b.png", from: "OPS/Text") == "OPS/Images/a b.png", "archive paths resolve relative to the file")

    // Books in a folder.
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: "margarine-epub-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? fm.removeItem(at: root) }
    try? fm.createDirectory(at: root.appending(path: "Books"), withIntermediateDirectories: true)
    try? sampleData.write(to: root.appending(path: "Books/Sample.epub"))
    try? Data("PK but not really".utf8).write(to: root.appending(path: "Books/Broken.epub"))
    try? Data("# Notes".utf8).write(to: root.appending(path: "notes.md"))

    let tree = FolderScanner.scan(root: root)
    check(tree.documents == ["Books/Broken.epub", "Books/Sample.epub/OEBPS/text/ch1.xhtml", "Books/Sample.epub/OEBPS/text/ch2.xhtml",
                             "Books/Sample.epub/OEBPS/text/ch3.xhtml", "notes.md"], "a book's chapters in the reading order: \(tree.documents)")
    let books = tree.nodes.first { $0.id == "Books" }?.children ?? []
    check(books.map(\.id) == ["Books/Broken.epub", "Books/Sample.epub"], "books in the tree: \(books.map(\.id))")
    check(books.last?.isFolder == true && books.last?.title == "Reading Books in Margarine", "a book is a folder titled with the book's title")
    check(books.last?.children?.first?.title == "Books on the Shelf", "chapters are titled from the contents")
    check(books.first?.isFolder == false && books.first?.title == "Broken", "a book that can't be read is one document")
    check(tree.titles["Books/Sample.epub/OEBPS/text/ch2.xhtml"] == "What Comes Along", "titles by path")
    check(!tree.isBook && tree.unopenedBooks.isEmpty, "a folder, nothing waiting in iCloud")

    check(DocumentSource.locate("notes.md", in: root) == .file(root.appending(path: "notes.md").standardizedFileURL), "a plain file")
    check(DocumentSource.locate("../outside.md", in: root) == nil, "nothing outside the folder")
    if case .chapter(let book, let entry) = DocumentSource.locate("Books/Sample.epub/OEBPS/text/ch1.xhtml", in: root) {
        check(book.lastPathComponent == "Sample.epub" && entry == "OEBPS/text/ch1.xhtml", "a chapter: \(book) \(entry)")
    } else {
        check(false, "a chapter path leads into the book")
    }
    check((try? DocumentSource.text("Books/Sample.epub/OEBPS/text/ch1.xhtml", in: root))?.hasPrefix("# Books on the Shelf") == true,
          "reading a chapter")
    check((try? DocumentSource.data("Books/Sample.epub/OEBPS/images/shelf.svg", in: root))?.isEmpty == false, "an image inside a book")
    check((try? DocumentSource.text("Books/Broken.epub", in: root))?.contains("can’t open this book") == true,
          "a damaged book reads as an explanation")
    check((try? DocumentSource.text("notes.md", in: root)) == "# Notes", "a Markdown file reads as before")

    // A book added to the Library on its own.
    let single = FolderScanner.scan(root: root.appending(path: "Books/Sample.epub"))
    check(single.isBook && single.documents == ["OEBPS/text/ch1.xhtml", "OEBPS/text/ch2.xhtml", "OEBPS/text/ch3.xhtml"],
          "a book on its own lists its chapters: \(single.documents)")
    check((try? DocumentSource.text("OEBPS/text/ch3.xhtml", in: root.appending(path: "Books/Sample.epub")))?.hasPrefix("# What Stays Behind") == true,
          "and reads them")
    check(FolderScanner.title(forFileName: "Novel.epub") == "Novel", "book file titles drop the extension")

    // Titles from converted chapters read as plain text.
    check(MarkdownOutline.plainText("\\*Hi\\* &lt;b> snake\\_case &amp; [link](<x.xhtml>)") == "*Hi* <b> snake_case & link",
          "escapes and entities are undone in plain text: \(MarkdownOutline.plainText("\\*Hi\\* &lt;b> snake\\_case &amp; [link](<x.xhtml>)"))")
}

/// A ZIP archive with every file stored uncompressed (the reader doesn't check CRCs).
func storedZip(_ files: [(String, String)]) -> Data {
    var out = Data()
    var central = Data()
    func u16(_ v: Int, _ d: inout Data) { d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF)) }
    func u32(_ v: Int, _ d: inout Data) { u16(v & 0xFFFF, &d); u16((v >> 16) & 0xFFFF, &d) }
    for (name, text) in files {
        let nameData = Data(name.utf8)
        let body = Data(text.utf8)
        let offset = out.count
        u32(0x0403_4B50, &out); u16(20, &out); u16(0x0800, &out); u16(0, &out); u16(0, &out); u16(0, &out)
        u32(0, &out); u32(body.count, &out); u32(body.count, &out); u16(nameData.count, &out); u16(0, &out)
        out.append(nameData); out.append(body)
        u32(0x0201_4B50, &central); u16(20, &central); u16(20, &central); u16(0x0800, &central); u16(0, &central)
        u16(0, &central); u16(0, &central); u32(0, &central); u32(body.count, &central); u32(body.count, &central)
        u16(nameData.count, &central); u16(0, &central); u16(0, &central); u16(0, &central); u16(0, &central)
        u32(0, &central); u32(offset, &central)
        central.append(nameData)
    }
    let directoryOffset = out.count
    out.append(central)
    u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(files.count, &out); u16(files.count, &out)
    u32(central.count, &out); u32(directoryOffset, &out); u16(0, &out)
    return out
}
