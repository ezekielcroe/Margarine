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
}

enum ReaderEvent {
    case rendered(RenderInfo)
    case metaTapped
    case position(ReaderPosition, progress: Double, byUser: Bool)
    case tap
    case edge(next: Bool)
    case open(path: String, fragment: String?)
    case external(URL)
    case annotationTapped(UUID)
    case annotationsPainted(unattached: [UUID])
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
    var path: String
    var markdown: String
    var flavour: String
    var repairs: Bool
    var position: ReaderPosition?
    var atEnd: Bool
    var fragment: String?
    var annotations: [AnnotationDTO]
    var next: Next?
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

nonisolated struct FragmentPayload: Encodable, Sendable {
    var html: String
    var kind: String
    var settings: ReaderSettingsPayload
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
    var selectionActive = false
    var lastPosition: ReaderPosition?
    /// Bookmarks on the current page (paged) or in view (scroll).
    var visibleBookmarks: [UUID] = []
    /// Find in page: number of matches (capped; `findHasMore` when there are more) and the current one.
    var findCount = 0
    var findIndex = -1
    var findHasMore = false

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
            let marks = (dict["marks"] as? [String] ?? []).compactMap(UUID.init(uuidString:))
            if marks != visibleBookmarks { visibleBookmarks = marks }
            onEvent?(.position(position, progress: progress, byUser: dict["user"] as? Bool ?? false))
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
            onEvent?(.annotationsPainted(unattached: ids))
        case "expand":
            if let html = dict["html"] as? String {
                onEvent?(.expand(ExpandedBlock(kind: dict["kind"] as? String ?? "table", html: html)))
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
        let fileURL: URL?
        switch url.host() {
        case "app":
            fileURL = Self.readerFiles[url.lastPathComponent]
        case "folder":
            fileURL = folderFile(for: url)
        default:
            fileURL = nil
        }
        guard let fileURL else { return fail(task) }
        // Off the main thread: an image still in iCloud downloads first, and that must not freeze the app.
        let id = ObjectIdentifier(task)
        running[id] = task
        Task.detached(priority: .userInitiated) { [weak self] in
            let data = try? DocumentLoader.readData(at: fileURL)
            await self?.finish(id, url: url, fileURL: fileURL, data: data)
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        running[ObjectIdentifier(task)] = nil
    }

    private func finish(_ id: ObjectIdentifier, url: URL, fileURL: URL, data: Data?) {
        guard let task = running.removeValue(forKey: id) else { return } // stopped meanwhile
        guard let data else { return fail(task) }
        let mime = UTType(filenameExtension: fileURL.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": mime, "Content-Length": String(data.count)])!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    private func fail(_ task: any WKURLSchemeTask) {
        task.didFailWithError(URLError(.fileDoesNotExist))
    }

    private func folderFile(for url: URL) -> URL? {
        guard let root = folderRoot else { return nil }
        return FolderAccess.file(atRelativePath: url.path(percentEncoded: false), in: root)
    }
}
