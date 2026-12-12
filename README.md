# Margarine

A free, read-only reader for Markdown files and DRM-free EPUB books, for iPhone. Add a folder from Files, iCloud Drive or another file provider, and Margarine reads every Markdown file in it, subfolders included, in order, like the chapters of a book. You can highlight, add notes and bookmark pages, then export them as a separate file. Margarine never changes your files.

It is built for the iPhone Duo (folded, unfolded and half-open) as well as other recent iPhones.

## Features

**Folders as books**
- Every `.md` / `.markdown` file in a folder and its subfolders, in natural order (`2-setup.md` before `10-faq.md`)
- Page mode with page turns that carry on into the next file, or one long scroll
- Files list, contents from headings, and search across a document, a whole folder or your notes
- Relative links between files open in the app, with Back to return to the exact place
- DRM-free EPUB books, with chapters as documents

**Highlights and notes**
- Four highlight colours, notes on any highlight, and page bookmarks
- Highlights are anchored to their text, so they survive edits to the file. If a passage can't be found, its highlight is kept in an Unattached list instead of being lost
- Export one document or a whole folder as readable Markdown or as JSON with every detail
- Optional automatic export of a folder's highlights to a folder you choose
- Tap the page address in the bottom bar to copy a citation; hold it to copy a `margarine://` link back to that paragraph

**Rendering**
- GitHub-flavoured Markdown: tables, task lists, footnotes and callouts, plus code highlighting and KaTeX maths
- Front matter (YAML or TOML) is shown as a title block, never as raw text
- Detects the Markdown flavour (GFM, Obsidian-style, AI chat exports, strict CommonMark), with a per-document or per-folder override
- Fixes common structural slips for display only (an unclosed code fence, `#Heading` with no space, ragged tables) and lists every fix it made

**Reading**
- Light, sepia, dark and true-black themes; font, size, line spacing, line length and justification; fonts added from Files
- On the unfolded Duo: two-page spreads, a side panel, and split view to read two places in a folder side by side
- The reading position survives folding, rotation, font changes and relaunches
- Hardware-keyboard page turns; Reduce Motion is respected

## Privacy

Margarine has no account, analytics, ads or tracking, and it makes no network requests. The reader page's Content-Security-Policy blocks every remote load (`connect-src 'none'`; images only from the app's own `margarine:` scheme). Highlights, reading positions and settings stay on the device until you export them. See [`docs/privacy.html`](docs/privacy.html) and the privacy manifest at [`Margarine/PrivacyInfo.xcprivacy`](Margarine/PrivacyInfo.xcprivacy).

## Requirements

- Xcode 27.2 or later
- iOS 27.0 or later (the iPhone Duo simulator covers the cover screen, the unfolded screen and half-open postures)
- Node.js, for the reader-page tests

## Build and run

1. Open `Margarine.xcodeproj` in Xcode.
2. Pick the `Margarine` scheme and a simulator or device, then press Run.

The project uses Xcode's synchronised folders: any file added under `Margarine/` joins the app target automatically.

## Tests

```bash
Tests/run-tests.sh
```

This runs the reader-page tests (`Tests/reader`, Node.js) and the Swift logic tests (`Tests/swift`, compiled with `swiftc`: export, folder scanning, deep links, settings and EPUB). No simulator is needed.

## Project layout

| Path | What it holds |
|---|---|
| `Margarine/MargarineApp.swift` | App entry, splash hand-over and the SwiftData container |
| `Margarine/Views/` | Library, Settings, and the reader (`Views/Reader/`): sheets, panels and the web view host |
| `Margarine/Reader/` | The reader page: `reader.html`, `reader.css`, `reader.js` (layout, paging, positions, highlights, find) and `md-plugins.js` (Markdown rendering, flavour detection, repairs, front matter), plus vendored markdown-it, KaTeX and highlight.js |
| `Margarine/Folder/` | Folder access (security-scoped bookmarks), scanning, search, EPUB reading and deep links |
| `Margarine/Models/` | SwiftData models (`LibraryFolder`, `DocumentState`, `Annotation`), settings, front matter and fonts |
| `Margarine/Export/` | Highlight export (Markdown and JSON) and automatic export |
| `Margarine/Samples/` | The welcome tour folder bundled with the app |
| `Tests/` | Reader-page and Swift logic tests |
| `docs/` | The support page and privacy policy, ready for GitHub Pages |

## How it fits together

The app shell is SwiftUI. Each document is rendered in a `WKWebView` by the bundled reader page.
- **Swift to page:** `margarine.<function>(json)`, for example `render`, `applySettings`, `setAnnotations` and `setNeighbours`.
- **Page to Swift:** `window.webkit.messageHandlers.margarine`, carrying messages such as `rendered`, `position`, `edge` and `advanced`.
- **Files:** served to the page through the `margarine://` scheme, limited to the open folder.
- **Positions:** stored as a source line plus a fraction of the block, never a pixel offset or page number, so they survive any change of layout.
- **Next and previous documents:** both are read ahead and handed to the page, so a page turn past either end slides straight into them.

## Third-party code

markdown-it, markdown-it-footnote, KaTeX and highlight.js are bundled under their own licences, listed in full in [`Margarine/Reader/ThirdPartyLicenses.txt`](Margarine/Reader/ThirdPartyLicenses.txt).

## Licence

<!-- Choose a licence for Margarine's own code and state it here (for example "All rights reserved" or MIT). -->
Not yet specified.
