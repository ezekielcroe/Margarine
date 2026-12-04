# Deslopify report: Margarine

## Summary

Margarine is a free, read-only Markdown reader for iPhone (the Duo and slab iPhones). You add a folder, and it reads the folder's Markdown files like the chapters of a book. Highlights, notes and bookmarks live only in the app and can be exported as Markdown or JSON. It's not released yet: so far only the owner uses it, on their own device.

**Scope.** Clean and fix, on branch `deslopify/2026-12-04`, one commit per changeset. Every file of the app's own code was reviewed. The vendored libraries (markdown-it, KaTeX, highlight.js) were not.

**Critical flows assumed** (not stated in intake):
1. Opening a folder and reading, in scroll and paged modes.
2. Remembering the reading position, including when folding or unfolding the Duo.
3. Highlights, notes and bookmarks: they must never be lost, and must stay attached to the right passage.
4. Export.
5. The read-only promise: the user's files are never changed.

**Overall state.** Healthy for a quickly built app.
- The structure is clear and there's almost no dead or duplicated code. There's no copy-paste sprawl and none of the abandoned attempts typical of vibe-coded projects.
- The reader page already blocks the main risk of showing raw HTML from documents. Its content security policy allows no inline scripts and no network requests.
- The read-only promise holds. The app only ever writes to its own sample folder and a temporary export folder.

The most serious issues:
- Tests existed only in a temporary folder outside the project.
- Several failed saves were silently ignored. A highlight could fail to save without the reader ever knowing.
- Text files in older encodings came out as garbage.

## How to run and verify

- **App:** open `Margarine.xcodeproj` in Xcode and run the `Margarine` scheme. iOS 27 is the target. The iPhone Duo simulator covers both screens.
- **Logic tests:** `Tests/run-tests.sh`. It needs Xcode (for `swiftc`) and Node.js; no simulator.

## Inventory

| Area | What's there |
|---|---|
| Stack | Swift 6 with SwiftUI and SwiftData, plus a WKWebView-hosted reader page in plain JS. iOS 27. Main-actor isolation by default. Xcode synchronised folders, so new files are picked up automatically. |
| Entry | `MargarineApp.swift` → `LibraryView` → `FolderReaderView` (one per folder) |
| Screens | Library; Settings; Reader, with sheets for Files, Contents, Bookmarks and highlights, Format, Flavour, Document info, and the annotation editor; full-screen view for tables, code, images and maths |
| Data | SwiftData: `LibraryFolder` (with a security-scoped bookmark), `DocumentState` (position, progress, flavour), `Annotation`. UserDefaults: reader settings, appearance, front-matter display |
| Reader page | `Reader/reader.html`, `reader.css`, `reader.js` (layout, paging, positions, annotations, find, title block), `md-plugins.js` (Markdown rendering, flavour detection, repairs, front matter) |
| Bridge | Swift → JS via `margarine.<fn>(json)`; JS → Swift via `webkit.messageHandlers.margarine`. Files are served through a `margarine://` scheme limited to the open folder |
| Vendored | markdown-it 15.0.3, markdown-it-footnote 4.0.0, KaTeX 0.19.1, highlight.js 11.12.0. `npm audit` on these versions: 0 vulnerabilities |
| External services | None. No network access: the page's content security policy blocks connections and remote images |
| Secrets / env | None used, none found |
| Automated checks | Xcode build: 0 warnings. No SwiftLint or Periphery installed. Manual unused-function scan of the JS: nothing unused |

## Changes made

_(filled in as changesets land)_

## Bugs found

| Severity | What happens | Where | Status |
|----------|--------------|-------|--------|

## Questions for you

## Tests added

## Remaining cleanup

## UX/UI recommendations
