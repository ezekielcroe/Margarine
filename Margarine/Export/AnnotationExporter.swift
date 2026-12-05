import Foundation
import SwiftData
import UIKit

extension Bundle {
    /// "1.0 (3)": the marketing version and build number, as Settings and exports show them.
    var displayVersion: String {
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

enum ExportFormat {
    case markdown, json, webAnnotation

    var fileExtension: String { self == .markdown ? "md" : "json" }

    /// Added to the file name, so the two JSON files don't share a name.
    var nameSuffix: String { self == .webAnnotation ? " (Web Annotation)" : "" }
}

/// Gathers annotations from the store into an `AnnotationExport`, writes it to a temporary file and
/// hands it to the share sheet. Nothing is ever written into the user's folder: the share sheet's
/// "Save to Files" is the only way an export lands there, and only where the user picks.
enum AnnotationExporter {
    /// `nil` when there is nothing to export.
    static func snapshot(scope: AnnotationExport.Scope, folder: LibraryFolder, currentPath: String?,
                         session: FolderSession, context: ModelContext) async -> AnnotationExport? {
        let folderID = folder.id
        let descriptor: FetchDescriptor<Annotation>
        let sort = [SortDescriptor(\Annotation.line), SortDescriptor(\Annotation.createdAt)]
        if scope == .document {
            guard let path = currentPath else { return nil }
            descriptor = FetchDescriptor(predicate: #Predicate { $0.folderID == folderID && $0.path == path }, sortBy: sort)
        } else {
            descriptor = FetchDescriptor(predicate: #Predicate { $0.folderID == folderID }, sortBy: sort)
        }
        guard let annotations = try? context.fetch(descriptor), !annotations.isEmpty else { return nil }

        // Documents in reading order; any whose file has gone (renamed or deleted) at the end, so
        // their annotations are still exported.
        let byPath = Dictionary(grouping: annotations, by: \.path)
        let order = Dictionary(session.documents.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let paths = byPath.keys.sorted { a, b in
            let ia = order[a] ?? .max, ib = order[b] ?? .max
            return ia != ib ? ia < ib : a.localizedStandardCompare(b) == .orderedAscending
        }

        var documents: [AnnotationExport.Document] = []
        for path in paths {
            let text = try? await session.read(path)
            let headings = text.map(MarkdownOutline.headings(in:)) ?? []
            let title = text.flatMap(MarkdownOutline.title(in:)) ?? session.title(for: path)
            let front = text.flatMap(FrontMatter.summary(in:))
            let items = (byPath[path] ?? []).map { annotation in
                AnnotationExport.Item(
                    id: annotation.id,
                    kind: annotation.kind,
                    color: annotation.color,
                    quote: annotation.quote,
                    prefix: annotation.prefix,
                    suffix: annotation.suffix,
                    line: annotation.line + 1,
                    heading: MarkdownOutline.heading(before: annotation.line, in: headings)?.text,
                    note: annotation.note,
                    createdAt: annotation.createdAt,
                    modifiedAt: annotation.modifiedAt,
                    tags: annotation.tags,
                    paragraph: annotation.paragraph > 0 ? annotation.paragraph : nil
                )
            }
            documents.append(AnnotationExport.Document(
                path: path, title: title,
                authors: front.flatMap { $0.authors.isEmpty ? nil : $0.authors },
                date: front?.date,
                annotations: items
            ))
        }

        return AnnotationExport(
            exportedAt: Date(),
            app: AnnotationExport.App(name: "Margarine", version: Bundle.main.displayVersion),
            scope: scope,
            folder: AnnotationExport.Folder(id: folder.id, name: folder.name),
            documents: documents
        )
    }

    static func write(_ export: AnnotationExport, as format: ExportFormat,
                      options: AnnotationExport.MarkdownOptions = .init()) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Export", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: directory) // only ever holds the latest export
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "\(export.suggestedFileName)\(format.nameSuffix).\(format.fileExtension)")
        try data(export, as: format, options: options).write(to: url, options: .atomic)
        return url
    }

    static func data(_ export: AnnotationExport, as format: ExportFormat,
                     options: AnnotationExport.MarkdownOptions = .init()) throws -> Data {
        switch format {
        case .markdown: Data(export.markdown(options: options).utf8)
        case .json: try export.json()
        case .webAnnotation: try export.webAnnotations()
        }
    }

    struct ImportSummary {
        var added = 0
        var alreadyHere = 0
        /// Documents named in the file that aren't in this folder; their annotations are imported
        /// anyway, and show if the file appears.
        var missingDocuments: Set<String> = []
    }

    /// Adds the annotations in a Margarine JSON or Web Annotation export to this folder. Ones already
    /// here (the same ID) are left as they are, so importing twice adds nothing.
    static func importFile(_ url: URL, into folder: LibraryFolder, session: FolderSession,
                           context: ModelContext) throws -> ImportSummary {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let items = try AnnotationExport.importItems(from: try DocumentLoader.readData(at: url))
        let folderID = folder.id
        let existing = Set(((try? context.fetch(FetchDescriptor<Annotation>(predicate: #Predicate { $0.folderID == folderID }))) ?? []).map(\.id))
        var summary = ImportSummary()
        for imported in items {
            let item = imported.item
            if existing.contains(item.id) { summary.alreadyHere += 1; continue }
            let anchor = SelectionAnchor(quote: item.quote, prefix: item.prefix, suffix: item.suffix, line: max(0, item.line - 1))
            let annotation = Annotation(folderID: folderID, path: imported.path, color: item.color, anchor: anchor)
            annotation.id = item.id
            annotation.kind = ["highlight", "bookmark", "note"].contains(item.kind) ? item.kind : "highlight"
            annotation.note = item.note
            annotation.tags = item.tags ?? []
            annotation.paragraph = item.paragraph ?? 0
            annotation.createdAt = item.createdAt
            annotation.modifiedAt = item.modifiedAt
            context.insert(annotation)
            summary.added += 1
            if !session.contains(imported.path) { summary.missingDocuments.insert(imported.path) }
        }
        try context.save()
        return summary
    }

    /// Presents the system share sheet from whatever is frontmost (the reader, or a sheet over it).
    static func share(_ url: URL) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
              var top = scene.keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }

        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        top.present(controller, animated: true)
    }

}
