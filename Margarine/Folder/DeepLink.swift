import Foundation
import Observation

/// A link to a place in a document: `margarine://open?folder=<id>&name=<folder name>&path=<file>&line=<n>`,
/// optionally with `annotation=<id>` to land on a highlight or note.
///
/// The folder ID is this device's Library entry; the folder name and path find the place when the ID
/// doesn't match (the folder was removed and added again). Links never carry any of the document's text.
nonisolated struct DeepLink: Equatable, Sendable {
    static let scheme = "margarine"
    static let host = "open"

    var folderID: UUID?
    var folderName: String?
    var path: String
    /// 0-based source line of the block to open at.
    var line: Int?
    var annotationID: UUID?

    init(folderID: UUID?, folderName: String?, path: String, line: Int? = nil, annotationID: UUID? = nil) {
        self.folderID = folderID
        self.folderName = folderName
        self.path = path
        self.line = line
        self.annotationID = annotationID
    }

    var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.host
        var items: [URLQueryItem] = []
        if let folderID { items.append(URLQueryItem(name: "folder", value: folderID.uuidString)) }
        if let folderName { items.append(URLQueryItem(name: "name", value: folderName)) }
        items.append(URLQueryItem(name: "path", value: path))
        if let line { items.append(URLQueryItem(name: "line", value: String(line + 1))) }
        if let annotationID { items.append(URLQueryItem(name: "annotation", value: annotationID.uuidString)) }
        components.queryItems = items
        // URLComponents leaves "+" alone in queries, and some apps read it as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, url.host()?.lowercased() == Self.host,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> String? { items.first(where: { $0.name == name })?.value }
        guard let path = value("path"), !path.isEmpty else { return nil }
        self.path = path
        folderID = value("folder").flatMap(UUID.init(uuidString:))
        folderName = value("name")
        line = value("line").flatMap(Int.init).map { max(0, $0 - 1) }
        annotationID = value("annotation").flatMap(UUID.init(uuidString:))
    }
}

/// Hands a link that opened the app to the Library (which finds the folder) and then to that
/// folder's reader (which finds the place).
@Observable
final class DeepLinkRouter {
    /// A link waiting to be shown, with `folderID` set to the Library folder it resolved to.
    var pending: DeepLink?
    /// A link that arrived before the Library could resolve it.
    var incoming: DeepLink?

    func handle(_ url: URL) {
        guard let link = DeepLink(url: url) else { return }
        incoming = link
    }
}
