import Foundation
import Observation
import UIKit
import UniformTypeIdentifiers
import WebKit

// MARK: - Messages from the reader page

nonisolated struct RenderInfo: Decodable, Equatable, Sendable {
    struct Repair: Decodable, Equatable, Hashable, Sendable {
        var kind: String
        var line: Int
        var detail: String
    }

    struct Heading: Decodable, Equatable, Hashable, Sendable {
        var level: Int
        var text: String
        var id: String
        var line: Int
    }

    var flavour: String
    var flavourName: String
    var choice: String
    var detected: String
    var confidence: String
    var reasons: [String]
    var repairs: [Repair]
    var headings: [Heading]
    var title: String?
    var meta: DocumentMeta?
    var unattached: [String]
    /// Each attached annotation's paragraph number, by id.
    var paras: [String: Int]?
}

/// Where the reader is, as an address that stays the same at any size: the nearest heading above
/// and the paragraph number under it, plus how much text is left (for progress and time left).
nonisolated struct ReaderAddress: Decodable, Equatable, Sendable {
    /// Empty before the first heading.
    var heading: String
    var headingLine: Int
    /// 0 on a heading itself.
    var para: Int
    var wordsLeft: Int
    var totalWords: Int

    /// "The Harbour · ¶12", or "¶12" before any heading.
    var label: String {
        let para = para > 0 ? "¶\(para)" : ""
        return [heading, para].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Minutes of reading left, at an average 230 words a minute.
    var minutesLeft: Int { Int((Double(wordsLeft) / 230).rounded(.up)) }
}

/// A document's front matter as the reader page parsed it (see `describeFrontMatter` in md-plugins.js).
nonisolated struct DocumentMeta: Decodable, Equatable, Sendable {
    struct Field: Decodable, Equatable, Hashable, Sendable {
        /// As written in the file.
        var key: String
        /// What a show/hide choice is stored under: the role for known fields, else `field:<key>`.
        var id: String
        /// title, subtitle, byline, date, updated, description, tags, status, source, lang, dir, aliases; nil if unknown.
        var role: String?
        var label: String
        var text: String
        var items: [String]?
        /// Whether it can appear in the title block (false for language, aliases and the like).
        var page: Bool

        var display: String { items.map { $0.joined(separator: ", ") } ?? text }
    }

    var format: String
    var raw: String
    var partial: Bool
    var fields: [Field]
    var lang: String?
    var dir: String?
}

nonisolated struct MetaPrefsPayload: Encodable, Sendable {
    var show: Bool
    var visibility: [String: Bool]
}

struct ExpandedBlock: Identifiable {
    let id = UUID()
    var kind: String
    var html: String
    /// Where it is on the page, for the viewer to grow out of.
    var frame: CGRect = .zero
    /// The width of the page it came from.
    var pageWidth: CGFloat = 0
}

enum ReaderEvent {
    case rendered(RenderInfo)
    case metaTapped
    case position(ReaderPosition, progress: Double, byUser: Bool)
    case tap
    case edge(next: Bool)
    /// The page went on to a neighbour it already had (see `setNeighbours`) and rendered it itself.
    case advanced(path: String, next: Bool)
    case open(path: String, fragment: String?)
    case external(URL)
    case annotationTapped(UUID)
    case annotationsPainted(unattached: [UUID], paras: [UUID: Int])
    case footnoteBack(fragment: String)
    case expand(ExpandedBlock)
    case copy(String)
    case missingLink(String)
    case menuHighlight(withNote: Bool)
    case contentProcessRestarted
}

// MARK: - Payloads to the reader page

nonisolated struct FolderPayload: Encodable, Sendable {
    struct Signals: Encodable, Sendable { var obsidian: Bool }
    var files: [String]
    var signals: Signals
}

nonisolated struct RenderPayload: Encodable, Sendable {
    struct Next: Encodable, Sendable { var title: String }
    /// The book a chapter belongs to: its title, and whether this is its last file (the only one
    /// that ends with an end page).
    struct Book: Encodable, Sendable {
        var title: String
        var last: Bool
    }
    var path: String
    var markdown: String
    var flavour: String
    var repairs: Bool
    var position: ReaderPosition?
    var atEnd: Bool
    /// How far through to open it, 0...1 (from the slider).
    var progress: Double? = nil
    var fragment: String?
    var annotations: [AnnotationDTO]
    var next: Next?
    var book: Book?
}

/// The documents either side of the open one, ready to render the moment a page turn reaches them.
nonisolated struct NeighboursPayload: Encodable, Sendable {
    var forPath: String
    var next: RenderPayload?
    var prev: RenderPayload?
}

nonisolated struct InsetsPayload: Encodable, Equatable, Sendable {
    var top: Double
    var left: Double
    var bottom: Double
    var right: Double
    /// How far a camera cut-out reaches in from the top or bottom edge (the Duo cover screen).
    /// Pages start or end beyond it; text may run underneath it horizontally.
    var cutoutTop: Double = 0
    var cutoutBottom: Double = 0
}

nonisolated struct FindAtPayload: Encodable, Sendable {
    var query: String
    var line: Int
}

struct LineFit: Equatable {
    var characters: Int
    var columns: Int
    /// Lines are too short to justify well, so they are set ragged-right whatever Justify says.
    var ragged: Bool = false
}

nonisolated struct FragmentPayload: Encodable, Sendable {
    var html: String
    var kind: String
    var settings: ReaderSettingsPayload
    /// Keep the block to the screen's width instead of scrolling across it.
    var fit: Bool
}

/// Owns one reader web view: queues calls until the page is ready, and turns page
/// messages into `ReaderEvent`s.
@Observable
final class ReaderController: NSObject {
    var info: RenderInfo?
    var page = 0
    var pageCount = 1
    var progress = 0.0
    var isPaged = false
    /// A page is being turned: what lies over the page (its header and footer) steps aside.
    var isTurning = false
    /// This page carries no running header: a chapter's opening page, or an end page.
    var isBarePage = true
    var selectionActive = false
    var lastPosition: ReaderPosition?
    /// The reading position as an address ("Heading · ¶12"), with words left.
    var address: ReaderAddress?
    /// A footnote is open over the page.
    var popoverOpen = false
    /// Bookmarks on the current page (paged) or in view (scroll).
    var visibleBookmarks: [UUID] = []
    /// Find in page: number of matches (capped; `findHasMore` when there are more) and the current one.
    var findCount = 0
    var findIndex = -1
    var findHasMore = false
    /// How many characters a line holds at the page's current width before the line length setting
    /// narrows it, and how many columns (pages side by side) share that width. Nil until laid out.
    var lineFit: LineFit?

    @ObservationIgnored var onEvent: ((ReaderEvent) -> Void)?
    @ObservationIgnored var schemeHandler = ReaderSchemeHandler()
    @ObservationIgnored private weak var webView: WKWebView?
    @ObservationIgnored private var isReady = false
    @ObservationIgnored private var queue: [String] = []

    func attach(_ webView: WKWebView) {
        self.webView = webView
        isReady = false
    }

    // MARK: Calls into the page

    func run(_ script: String) {
        guard isReady, let webView else {
            queue.append(script)
            return
        }
        webView.evaluateJavaScript(script) { _, error in
            if let error { print("[reader] JS error: \(error.localizedDescription)") }
        }
    }

    func call(_ function: String, _ payload: some Encodable) {
        guard let data = try? JSONEncoder().encode(payload), let json = String(data: data, encoding: .utf8) else { return }
        run("margarine.\(function)(\(json))")
    }

    func call(_ function: String) {
        run("margarine.\(function)()")
    }

    func evaluateString(_ script: String) async -> String? {
        guard isReady, let webView else { return nil }
        return await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(script) { result, _ in
                continuation.resume(returning: result as? String)
            }
        }
    }

    /// A picture of part of the page as it is on screen.
    func snapshot(of rect: CGRect) async -> UIImage? {
        guard isReady, let webView else { return nil }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = rect
        configuration.afterScreenUpdates = false
        return try? await webView.takeSnapshot(configuration: configuration)
    }

    func captureSelection() async -> SelectionAnchor? {
        await captureAnchor("margarine.captureSelection()")
    }

    /// The opening words of the block at the reading position.
    func captureBookmark() async -> SelectionAnchor? {
        await captureAnchor("margarine.captureBookmark()")
    }

    private func captureAnchor(_ script: String) async -> SelectionAnchor? {
        guard let json = await evaluateString(script), let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SelectionAnchor?.self, from: data)
    }

    // MARK: Messages from the page

    func receive(_ body: Any) {
        guard let dict = body as? [String: Any], let type = dict["type"] as? String else { return }
        switch type {
        case "ready":
            isReady = true
            let pending = queue
            queue.removeAll()
            pending.forEach(run)
        case "rendered":
            if let info = decode(RenderInfo.self, dict) {
                self.info = info
                onEvent?(.rendered(info))
            }
        case "position":
            let position = ReaderPosition(line: dict["line"] as? Int ?? 0, frac: dict["frac"] as? Double ?? 0)
            lastPosition = position
            progress = dict["progress"] as? Double ?? 0
            page = dict["page"] as? Int ?? 0
            pageCount = dict["pageCount"] as? Int ?? 1
            isPaged = dict["paged"] as? Bool ?? false
            let bare = dict["bare"] as? Bool ?? true
            if bare != isBarePage { isBarePage = bare }
            let marks = (dict["marks"] as? [String] ?? []).compactMap(UUID.init(uuidString:))
            if marks != visibleBookmarks { visibleBookmarks = marks }
            let address = (dict["address"] as? [String: Any]).flatMap { decode(ReaderAddress.self, $0) }
            if address != self.address { self.address = address }
            onEvent?(.position(position, progress: progress, byUser: dict["user"] as? Bool ?? false))
        case "turning":
            isTurning = dict["on"] as? Bool ?? false
        case "layout":
            if let chars = dict["fit"] as? Int {
                lineFit = LineFit(characters: chars, columns: dict["columns"] as? Int ?? 1,
                                  ragged: dict["ragged"] as? Bool ?? false)
            }
        case "popover":
            popoverOpen = dict["open"] as? Bool ?? false
        case "footnoteBack":
            onEvent?(.footnoteBack(fragment: dict["fragment"] as? String ?? ""))
        case "find":
            findCount = dict["count"] as? Int ?? 0
            findIndex = dict["index"] as? Int ?? -1
            findHasMore = dict["more"] as? Bool ?? false
        case "selection":
            selectionActive = dict["active"] as? Bool ?? false
        case "tap":
            onEvent?(.tap)
        case "meta":
            onEvent?(.metaTapped)
        case "edge":
            onEvent?(.edge(next: (dict["dir"] as? String) == "next"))
        case "advanced":
            if let path = dict["path"] as? String {
                onEvent?(.advanced(path: path, next: (dict["dir"] as? String) == "next"))
            }
        case "open":
            if let path = dict["path"] as? String {
                let fragment = (dict["fragment"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                onEvent?(.open(path: path, fragment: fragment))
            }
        case "external":
            if let string = dict["url"] as? String, let url = URL(string: string) { onEvent?(.external(url)) }
        case "annotation":
            if let id = (dict["id"] as? String).flatMap(UUID.init(uuidString:)) { onEvent?(.annotationTapped(id)) }
        case "annotationsPainted":
            let ids = (dict["unattached"] as? [String] ?? []).compactMap(UUID.init(uuidString:))
            onEvent?(.annotationsPainted(unattached: ids, paras: Self.paras(dict["paras"])))
        case "expand":
            if let html = dict["html"] as? String {
                func number(_ key: String) -> Double { dict[key] as? Double ?? 0 }
                let frame = CGRect(x: number("x"), y: number("y"), width: max(1, number("width")), height: max(1, number("height")))
                onEvent?(.expand(ExpandedBlock(kind: dict["kind"] as? String ?? "table", html: html,
                                               frame: frame, pageWidth: number("screen"))))
            }
        case "copy":
            onEvent?(.copy(dict["text"] as? String ?? ""))
        case "missingLink":
            onEvent?(.missingLink(dict["href"] as? String ?? ""))
        case "log":
            print("[reader] \(dict["message"] ?? "")")
        default:
            break
        }
    }

    static func paras(_ value: Any?) -> [UUID: Int] {
        var out: [UUID: Int] = [:]
        for (key, n) in value as? [String: Any] ?? [:] {
            if let id = UUID(uuidString: key), let n = n as? Int { out[id] = n }
        }
        return out
    }

    private func decode<T: Decodable>(_ type: T.Type, _ dict: [String: Any]) -> T? {
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            print("[reader] decode \(T.self) failed: \(error)")
            return nil
        }
    }
}

extension ReaderController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Only the reader page itself may load; links are handled by the page via messages.
        if navigationAction.request.url?.scheme == "margarine", navigationAction.request.url?.host() == "app" {
            return .allow
        }
        return .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isReady = false
        webView.load(URLRequest(url: ReaderSchemeHandler.readerURL))
        (webView as? MargarineWebView)?.resendInsets()
        onEvent?(.contentProcessRestarted)
    }
}

/// WKUserContentController retains its handlers; this keeps the controller from leaking. Messages that
/// arrive before a controller is connected (a page loaded ahead of time) are held until it is.
final class WeakMessageProxy: NSObject, WKScriptMessageHandler {
    private weak var controller: ReaderController?
    private var held: [Any] = []

    func connect(_ controller: ReaderController) {
        self.controller = controller
        let pending = held
        held.removeAll()
        pending.forEach(controller.receive)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let controller { controller.receive(message.body) } else { held.append(message.body) }
    }
}

// MARK: - margarine:// scheme

/// Serves the bundled reader (`margarine://app/…`) and files from the open folder
/// (`margarine://folder/<relative path>`) so the page never needs file:// access.
final class ReaderSchemeHandler: NSObject, WKURLSchemeHandler {
    static let readerURL = URL(string: "margarine://app/reader.html")!

    var folderRoot: URL?

    private static let readerFiles: [String: URL] = {
        guard let html = Bundle.main.url(forResource: "reader", withExtension: "html")
            ?? Bundle.main.url(forResource: "reader", withExtension: "html", subdirectory: "Reader")
        else { return [:] }
        let dir = html.deletingLastPathComponent()
        var map: [String: URL] = [:]
        if let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator where map[url.lastPathComponent] == nil {
                map[url.lastPathComponent] = url
            }
        }
        return map
    }()

    /// Requests being read, by identity. A task WebKit stops is removed, and must never be answered.
    private var running: [ObjectIdentifier: any WKURLSchemeTask] = [:]

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return fail(task) }
        /// Reads the bytes; the extension gives the type.
        let read: @Sendable () throws -> Data
        let fileExtension: String
        switch url.host() {
        case "app":
            // Fonts the reader added live in the app's storage, not the bundle (see FontLibrary).
            let parts = url.pathComponents
            guard let fileURL = parts.count == 3 && parts[1] == "fonts"
                ? FontLibrary.fileURL(named: parts[2])
                : Self.readerFiles[url.lastPathComponent] else { return fail(task) }
            read = { try DocumentLoader.readData(at: fileURL) }
            fileExtension = fileURL.pathExtension
        case "folder":
            // A file in the folder, or one inside a book (an image in an EPUB), see DocumentSource.
            let path = url.path(percentEncoded: false)
            guard let root = folderRoot, DocumentSource.locate(path, in: root) != nil else { return fail(task) }
            read = { try DocumentSource.data(path, in: root) }
            fileExtension = (path as NSString).pathExtension
        default:
            return fail(task)
        }
        // Off the main thread: an image still in iCloud downloads first, and that must not freeze the app.
        let id = ObjectIdentifier(task)
        running[id] = task
        Task.detached(priority: .userInitiated) { [weak self] in
            let data = try? read()
            await self?.finish(id, url: url, fileExtension: fileExtension, data: data)
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        running[ObjectIdentifier(task)] = nil
    }

    private func finish(_ id: ObjectIdentifier, url: URL, fileExtension: String, data: Data?) {
        guard let task = running.removeValue(forKey: id) else { return } // stopped meanwhile
        guard let data else { return fail(task) }
        let mime = UTType(filenameExtension: fileExtension)?.preferredMIMEType ?? "application/octet-stream"
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": mime, "Content-Length": String(data.count)])!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    private func fail(_ task: any WKURLSchemeTask) {
        task.didFailWithError(URLError(.fileDoesNotExist))
    }
}
