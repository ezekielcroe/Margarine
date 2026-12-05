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

All on branch `deslopify/2026-12-04`, one commit each. `main` is untouched. After every commit, the logic tests passed and the app built with 0 warnings.

**Behaviour-preserving**

| Commit | What and why |
|---|---|
| `50bf76b` Add logic tests to the repo | The tests lived only in a temporary folder outside the project. They are now in `Tests/`, with new tests for folder scanning, text decoding and the folder boundary, and `Tests/run-tests.sh` runs them all. The folder-boundary check moved unchanged into `FolderAccess` so it can be tested. |
| `ea126ba` Ignore Xcode per-user state | Adds a `.gitignore` and stops tracking `xcuserdata` (one person's window layout). Your local copy is kept. |
| `54f24ee` Remove duplicated and dead code | The app-version helper existed twice; there's now one. Also removes a pointless wrapper, two page functions Swift never calls, and a leftover debug print. |
| `a7b7375` Show failed saves | Every save of highlights, notes, bookmarks and reading state was `try?`, so a failed save looked like success. Failures now show a toast. Removing a folder is now all or nothing, and adding a folder tells a permission problem apart from a failed save. |
| `5d9a220` Keep saved settings across updates | Settings were decoded all or nothing, so adding any new setting in an update would have silently reset all of them. They're now decoded field by field over the defaults. |
| `4d6c9dd` Split ReaderPanels.swift | 990 lines holding nine unrelated views became one file per panel. A pure move, with no code changes. |

**Bug fixes**: see the next section. The commits are `7ba961e`, `3e5996c`, `6a7237d`, `59b3594`, `5f49544`, `549cb9c` and `5e65995`.

## Bugs found

| Severity | What happens | Where | Status |
|----------|--------------|-------|--------|
| Medium | A file saved in an older encoding (Latin-1 / Windows-1252, common in old notes) showed as garbage: "café" became "捡曩". | `DocumentLoader` in `FolderScanner.swift` | Fixed (`7ba961e`), with tests |
| Medium | An image in a document that was still in iCloud froze the whole app while it downloaded. The page's files were read on the main thread. | `ReaderSchemeHandler` in `ReaderController.swift` | Fixed (`3e5996c`). Checked in the simulator: page, fonts, maths and highlighting all load |
| Medium | A failed save of a highlight, note or bookmark was silent, so the reader believed it was safe. | `FolderReaderView`, `LibraryView` | Fixed (`a7b7375`) |
| Medium | The reading position was only written to disk by SwiftData's autosave. It could be lost if iOS ended the app soon after you left it. | `FolderReaderView` | Fixed (`59b3594`): saved on going to the background and on leaving the folder |
| Low | The expanded view of a table, code block or image offered Highlight and Add Note on selected text, but they did nothing. | `MargarineWebView.buildMenu` | Fixed (`6a7237d`). Not seen in the simulator: no menu appeared in the screenshot |
| Low | Closing the Bookmarks and highlights sheet while renaming a bookmark threw away the new label. | `AnnotationsList` | Fixed (`549cb9c`) |
| Low | "Try again" on a folder that failed to open started folder access a second time without ending the first. | `FolderSession.open` | Fixed (`5f49544`) |
| Low | Done on the Flavour sheet redrew the page even with no changes, which cleared any selection. | `applyFlavour` | Fixed (`5e65995`) |
| Low | A symbolic link inside your folder that points outside it would let the page load that outside file. The boundary check compares paths without resolving links. Display only: the page has no network access, so nothing can leave the device. | `FolderAccess.file(atRelativePath:in:)` | Not fixed: very unlikely in practice. Easy to add if you want it |
| Latent | An update that added any new setting would have reset all your settings. | `SettingsStore` | Fixed (`5d9a220`), with tests |

**Checked and fine**
- **Read-only promise:** the app writes only to its own Application Support sample folder and a temporary Export folder. The user's folder is never written to.
- **Raw HTML in documents:** the reader page's content security policy blocks inline scripts, event handlers, network connections, frames and forms.
- **Folder boundary:** `..` traversal and look-alike sibling folders are refused, with tests.
- **Secrets:** none in the code.
- **Vendored libraries:** no known vulnerabilities.

## Questions for you

All three are answered.

1. **The sample folder can't really be removed.** Decision: it should be removable. **Done** (`f4664a3`): removing it now sticks, and Settings > Show Welcome Tour brings it back.
2. **The unused `Margarine_logo` image set.** It's now the source for the launch screen's logo (`a5c67c6`). The set itself is still unused by the app, and its 1× and 2× files are still identical.
3. **A document moved or deleted while open.** Decision: yes, say so. **Done** (`f4664a3`): the reader says it was moved or deleted and offers the next document still there, or the Files list.

## Tests added

Run everything with `Tests/run-tests.sh`. It takes about 10 seconds, needs no simulator, and exits non-zero on failure.

- **`Tests/reader/md-plugins.test.js` (59 checks):**
  - flavour detection, data-line mapping and headings
  - repairs (unclosed fences, heading spaces)
  - tables, tasks, code, images, footnotes, strict CommonMark
  - the front-matter parser: YAML lists, maps, block text, comments, partial blocks, TOML

  It runs against the exact library files the app bundles.
- **`Tests/swift/ExportTests.swift`:** Markdown and JSON export (escaping, grouping, bookmarks, bylines, round trip), heading outline, and front-matter summary.
- **`Tests/swift/FolderTests.swift`:**
  - reading order (README first, natural sort)
  - skipped folders, assets, `.obsidian` detection
  - text decoding (UTF-8, UTF-16 with and without a byte-order mark, Windows-1252)
  - the folder boundary
- **`Tests/swift/SettingsTests.swift`:** saved settings surviving added, unknown and unreadable fields.

A `knownBug(…)` helper in `main.swift` records wrong behaviour without failing the run, and starts failing once the behaviour is fixed. None are left.

**Not covered.** The biggest gap:
- `reader.js` (about 1,250 lines) has no automated tests. That covers paging, position restore, annotation anchoring, find and bookmarks.
- The SwiftUI views and the SwiftData flows have none either.

## Remaining cleanup

| Item | Why not done now | Effort |
|---|---|---|
| Tests for `reader.js` (paging, anchoring, find) | Needs a DOM environment: jsdom, which would need your permission to download, or an XCTest target hosting a WKWebView | Medium–large |
| An XCTest target instead of the shell runner | Adding a target means editing the Xcode project, which is safer done in Xcode itself | Small, done in Xcode |
| Split `FolderReaderView.swift` (about 800 lines) | Its state is `private` to the view, so splitting means widening access or restructuring into smaller views. Worth doing before the next big feature | Medium |
| Swap `print` diagnostics for `os.Logger` | Cosmetic; the prints are the useful ones (JS errors, failed saves) | Small |
| Resolve symbolic links in the folder-boundary check | See bugs; very low risk | Small |

## UX/UI recommendations

Agreed with you, and all done except VoiceOver (deferred by you). Commits `a5c67c6` and `f4664a3`.

| # | Change | Status |
|---|---|---|
| 1 | Flavour chip moved from the bottom bar into the Aa sheet (This document > Markdown flavour) | Done |
| 2 | Library "Continue:" shows the document's title | Done |
| 3 | Message when the open file is moved or deleted | Done |
| 4 | Arrow keys, Space / Shift-Space and Page Up/Down turn pages | Done. In the simulator the first key after a fresh launch is lost; check on the device with a keyboard |
| 5 | VoiceOver paging | Deferred |
| 6 | Splash screen with logo and name instead of a blank (black) launch screen | Done (your request) |
| 7 | Removable welcome tour, Show Welcome Tour in Settings, empty Library state | Done (your request) |

**Why opening a folder felt slow** (measured in the simulator with temporary timing logs, since removed):
- Rendering itself was fast: about 50 ms to parse and lay out a document, 30 ms for the page's scripts.
- Most of the wait (about 0.3–0.45 s on every folder open) was iOS starting a new web page process and loading the reader page.

The fix keeps one reader page loaded ahead of time while the Library is showing. Tap to text went from about 0.5 s to 0.1 s. A device may differ from the simulator; the same delay applies there, so the gain should carry over.

## Second pass: EPUB books (2026-12-05)

Before committing the EPUB work: two problems you found on your Duo, and a review of the new book code. Nothing is committed yet.

### Bugs found

| Severity | What happens | Where | Status |
|----------|--------------|-------|--------|
| High | In paged mode, showing or hiding the controls made the text reflow and jump. While the status bar animated, the page read the half-gone bar's space as real and laid out again around it. | `MargarineWebView.reportInsets` in `ReaderWebView.swift` | Fixed, **not yet checked on a device** (the simulator never showed it). For 0.6 s after the controls change, the page keeps the layout it already knows for that window size |
| High | Swiping back quickly in a book sometimes left the reader for the Library. Likely cause: iOS 26+ lets you swipe back from anywhere on the screen, and that swipe competes with the page-turn swipe. | `MargarineWebView.updateBackSwipe` | Fixed, **a hypothesis, not yet checked on a device**. The device's logs show no crash at that time, which fits a back swipe, not a crash. While a paged reader is on screen, only the edge swipe goes back; scroll mode is unchanged |
| Medium | Turning quickly through chapters could show the wrong one: a slow chapter that finished loading after a quicker, later one replaced it. The first chapter of a book is slow because the whole book is read for its links. | `open` and `openSecond` in `FolderReaderView.swift` | Fixed: a load that finishes after a later one started is dropped |
| Low | With the Files panel open beside the reader, its search field spanned the whole screen, over the reader. | `NavigatorList` | Fixed, checked in the simulator: the field now sits inside the panel |
| Low | The book cache kept an entry for every version of a book file it had seen. | `EpubCache` in `Epub.swift` | Fixed: one entry per book |

### Reviewed and fine

- **Converting chapters to Markdown** (`EpubMarkdown`): text is escaped, so a book can't produce Markdown, HTML or maths it didn't mean. Lines that would start a heading, list or quote are escaped. Rules are never `---`, which would start front matter. Covered by 65 checks in `md-plugins.test.js` and the Swift tests.
- **Copy-protected and damaged books** get a page that says why. Books whose only encryption hides their fonts open normally.
- **Read-only promise:** books are read in place; nothing is unpacked into your folder.

### Change you asked for

- **Dismissing the back pill.** The pill that appears after following a link, note or bookmark now has × on its right. It forgets the places to go back to, so the bottom bar's ↩ button goes too. Checked in the simulator.

### Still to check on your device

1. Paged mode: show and hide the controls a few times. The text should stay where it is, only partly covered by the controls.
2. In a book, swipe quickly back and forth through pages and across chapters. You should stay in the book. A swipe from the left edge should still go back to the Library.
