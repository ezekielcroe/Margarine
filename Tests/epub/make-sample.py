#!/usr/bin/env python3
"""Builds the sample EPUB that ships in the Welcome tour and that the Swift tests read.

    python3 Tests/epub/make-sample.py

Writes Margarine/Samples/Sample__05 Books__Reading Books in Margarine.epub (the tour's
"05 Books" folder). The output is the same on every run: fixed timestamps, fixed order.
"""
import pathlib
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
OUT = ROOT / "Margarine" / "Samples" / "Sample__05 Books__Reading Books in Margarine.epub"
STAMP = (2026, 12, 1, 9, 0, 0)

CONTAINER = """<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
"""

OPF = """<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:uuid:5f0c1d2e-7a4b-4c1e-9a55-margarine-sample</dc:identifier>
    <dc:title>Reading Books in Margarine</dc:title>
    <dc:creator>The Margarine Team</dc:creator>
    <dc:language>en</dc:language>
    <meta property="dcterms:modified">2026-12-01T09:00:00Z</meta>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="c2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
    <item id="c3" href="text/ch3.xhtml" media-type="application/xhtml+xml"/>
    <item id="art" href="images/shelf.svg" media-type="image/svg+xml"/>
    <item id="css" href="style.css" media-type="text/css"/>
  </manifest>
  <spine>
    <itemref idref="c1"/>
    <itemref idref="c2"/>
    <itemref idref="c3"/>
  </spine>
</package>
"""

NAV = """<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>Contents</title></head>
<body>
  <nav epub:type="toc">
    <h1>Contents</h1>
    <ol>
      <li><a href="text/ch1.xhtml">Books on the Shelf</a></li>
      <li><a href="text/ch2.xhtml">What Comes Along</a></li>
      <li><a href="text/ch3.xhtml">What Stays Behind</a></li>
    </ol>
  </nav>
</body>
</html>
"""

def page(title, body):
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="en">
<head>
  <title>{title}</title>
  <link rel="stylesheet" href="../style.css"/>
</head>
<body>
{body}
</body>
</html>
"""

CH1 = page("Books on the Shelf", """  <section epub:type="chapter">
    <h1>Books on the Shelf</h1>
    <p><img src="../images/shelf.svg" alt="A shelf of books"/></p>
    <p>Put an EPUB book in a folder and Margarine shows it in the folder&#8217;s files as a
    <em>folder of its own</em>: open it and its chapters are listed in reading order, each one a
    page you can scroll or turn, highlight and annotate.<a epub:type="noteref" href="#n1">1</a></p>
    <p>You can also add a single book to your Library with <strong>Add Folder</strong>. The book is
    read where it is, the same as a folder: Margarine never copies or changes it.</p>
    <p>Links between chapters work, including links to a place inside a chapter, such as
    <a href="ch2.xhtml#footnotes">how notes are shown</a>.</p>
    <aside epub:type="footnote" id="n1"><p>Highlights and notes in a book are exported like any
    others, with a link to the book file.</p></aside>
  </section>""")

CH2 = page("What Comes Along", """  <section epub:type="chapter">
    <h1>What Comes Along</h1>
    <p>Each chapter is turned into Markdown, so a book reads in Margarine&#8217;s typography:
    your font, size and theme.</p>
    <ul>
      <li>Headings, paragraphs, <i>emphasis</i> and <b>bold</b></li>
      <li>Lists, quotes and tables</li>
      <li>Images, and links between chapters</li>
    </ul>
    <blockquote><p>A book you can annotate is a book you can argue with.</p></blockquote>
    <h2 id="footnotes">Notes</h2>
    <p>Footnotes the book marks as such become footnotes here: tap the number to read the
    note.<sup><a href="#n2" id="r2">2</a></sup></p>
    <table>
      <thead><tr><th>In the book</th><th>In Margarine</th></tr></thead>
      <tbody>
        <tr><td>Chapter</td><td>Page in the file list</td></tr>
        <tr><td>Footnote</td><td>Footnote</td></tr>
        <tr><td>Book styling</td><td>Your reading settings</td></tr>
      </tbody>
    </table>
    <p id="n2"><a href="#r2">2</a>. This one is an older style of note: a numbered paragraph at
    the end of the chapter, linked both ways.</p>
  </section>""")

CH3 = page("What Stays Behind", """  <section epub:type="chapter">
    <h1>What Stays Behind</h1>
    <p>Some books can&#8217;t be read here:</p>
    <ol>
      <li><strong>Copy-protected books.</strong> Books with DRM open only in the app of the store
      that sold them. DRM-free books, from Standard Ebooks or Project Gutenberg for example, are
      fine.</li>
      <li><strong>Fixed-layout books</strong>, such as picture books and comics, lose their
      layout: their text and images show one after another.</li>
    </ol>
    <p>A book&#8217;s own fonts, colours and spacing are left out on purpose.</p>
    <p>Back to <a href="ch1.xhtml">the start</a>.</p>
  </section>""")

SVG = """<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 320 120" width="320" height="120">
  <rect x="0" y="104" width="320" height="8" rx="2" fill="#b08850"/>
  <rect x="30" y="30" width="26" height="74" rx="3" fill="#e0b84a"/>
  <rect x="60" y="20" width="22" height="84" rx="3" fill="#7d9d6a"/>
  <rect x="86" y="38" width="30" height="66" rx="3" fill="#c96e4b"/>
  <rect x="120" y="26" width="20" height="78" rx="3" fill="#5a7fa6"/>
  <rect x="150" y="44" width="28" height="60" rx="3" transform="rotate(-12 164 104)" fill="#e9d8a6"/>
</svg>
"""

CSS = "body { font-family: serif; color: #333; }\n"

def main():
    files = [
        ("META-INF/container.xml", CONTAINER),
        ("OEBPS/content.opf", OPF),
        ("OEBPS/nav.xhtml", NAV),
        ("OEBPS/text/ch1.xhtml", CH1),
        ("OEBPS/text/ch2.xhtml", CH2),
        ("OEBPS/text/ch3.xhtml", CH3),
        ("OEBPS/images/shelf.svg", SVG),
        ("OEBPS/style.css", CSS),
    ]
    with zipfile.ZipFile(OUT, "w") as z:
        # The "mimetype" file comes first and uncompressed, as EPUB requires.
        info = zipfile.ZipInfo("mimetype", STAMP)
        info.compress_type = zipfile.ZIP_STORED
        z.writestr(info, "application/epub+zip")
        for name, text in files:
            info = zipfile.ZipInfo(name, STAMP)
            info.compress_type = zipfile.ZIP_DEFLATED
            z.writestr(info, text.encode("utf-8"))
    print(OUT.relative_to(ROOT))

if __name__ == "__main__":
    main()
