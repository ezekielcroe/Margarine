import SwiftUI
import SwiftData

/// Search across the open folder's files, or across its notes and highlights, for the Find bar.
@Observable
final class FolderSearchModel {
    struct NoteHit: Identifiable, Equatable {
        var id: UUID
        var path: String
        var line: Int
        var kind: String
        var color: String
        var quote: String
        var note: String
        var tags: [String]
    }

    struct NoteGroup: Identifiable, Equatable {
        var id: String { path }
        var path: String
        var title: String
        var hits: [NoteHit]
    }

    private(set) var documents: [FolderSearch.Document]?
    private(set) var isIndexing = false
    /// Files still in iCloud, not searched rather than downloaded for a search.
    private(set) var skipped = 0
    private(set) var result: FolderSearch.Result?
    private(set) var notes: [NoteGroup] = []
    private(set) var noteCount = 0
    private(set) var lastQuery = ""

    /// Reads every downloaded file once; searches then run on what was read.
    func indexIfNeeded(_ session: FolderSession) async {
        guard documents == nil, !isIndexing, let root = session.rootURL else { return }
        isIndexing = true
        let paths = session.documents
        let titles = Dictionary(uniqueKeysWithValues: paths.map { ($0, session.title(for: $0)) })
        let (docs, skipped) = await Task.detached(priority: .userInitiated) { () -> ([FolderSearch.Document], Int) in
            var out: [FolderSearch.Document] = []
            var skipped = 0
            for path in paths {
                if let url = DocumentSource.backingFile(path, in: root),
                   let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
                   status != .current {
                    skipped += 1
                    continue
                }
                guard let text = try? DocumentSource.text(path, in: root) else { skipped += 1; continue }
                let title = MarkdownOutline.title(in: text) ?? titles[path] ?? path
                out.append(FolderSearch.document(path: path, title: title, text: text))
            }
            return (out, skipped)
        }.value
        documents = docs
        self.skipped = skipped
        isIndexing = false
    }

    /// The folder changed on disk: read it again next time.
    func invalidate() {
        documents = nil
        result = nil
    }

    func searchFolder(_ query: String) async {
        lastQuery = query
        guard let documents else { return }
        let found = await Task.detached(priority: .userInitiated) { FolderSearch.search(query, in: documents) }.value
        if lastQuery == query { result = found }
    }

    func searchNotes(_ query: String, folderID: UUID, session: FolderSession, context: ModelContext) {
        lastQuery = query
        let phrase = FolderSearch.fold(query.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        guard !phrase.isEmpty else { notes = []; noteCount = 0; return }
        let descriptor = FetchDescriptor<Annotation>(predicate: #Predicate { $0.folderID == folderID },
                                                     sortBy: [SortDescriptor(\.path), SortDescriptor(\.line)])
        let all = (try? context.fetch(descriptor)) ?? []
        let words = phrase.split(separator: " ").map(String.init)
        let matches = all.filter { a in
            let text = FolderSearch.fold([a.quote, a.note, a.tags.joined(separator: " ")].joined(separator: " "))
            return words.allSatisfy { text.contains($0) }
        }
        let order = Dictionary(session.documents.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let byPath = Dictionary(grouping: matches, by: \.path)
        notes = byPath.keys.sorted { (order[$0] ?? .max, $0) < (order[$1] ?? .max, $1) }.map { path in
            NoteGroup(path: path, title: session.title(for: path), hits: (byPath[path] ?? []).map {
                NoteHit(id: $0.id, path: $0.path, line: $0.line, kind: $0.kind, color: $0.color,
                        quote: $0.quote, note: $0.note, tags: $0.tags)
            })
        }
        noteCount = matches.count
    }
}

/// The results of a folder or notes search, above the Find bar: grouped by document, each hit with
/// the words around it and the heading it is under.
struct SearchResultsPanel: View {
    let scope: FindScope
    let model: FolderSearchModel
    let query: String
    let onFolderHit: (FolderSearch.Hit) -> Void
    let onNoteHit: (FolderSearchModel.NoteHit) -> Void

    var body: some View {
        Group {
            if scope == .folder {
                folderResults
            } else {
                noteResults
            }
        }
        .frame(maxWidth: 640)
        .frame(maxHeight: 340)
        .background(.regularMaterial, in: .rect(cornerRadius: 20))
        .clipShape(.rect(cornerRadius: 20))
    }

    @ViewBuilder
    private var folderResults: some View {
        if model.documents == nil {
            status("Reading the folder…", progress: true)
        } else if let result = model.result, model.lastQuery == query {
            if result.groups.isEmpty {
                status("No matches in this folder" + skippedNote)
            } else {
                List {
                    if result.allWords {
                        Text("No exact matches. These lines have all the words.")
                            .font(.footnote).foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                    }
                    ForEach(result.groups) { group in
                        Section {
                            ForEach(group.hits) { hit in
                                Button { onFolderHit(hit) } label: { folderRow(hit) }
                                    .buttonStyle(.plain)
                                    .listRowBackground(Color.clear)
                            }
                        } header: {
                            Text(group.title)
                        }
                    }
                    if result.truncated || model.skipped > 0 {
                        Text(footer(result))
                            .font(.footnote).foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contentMargins(.horizontal, 8, for: .scrollContent)
            }
        } else {
            status("Searching…", progress: true)
        }
    }

    private var skippedNote: String {
        model.skipped == 0 ? "." : ". \(model.skipped) file\(model.skipped == 1 ? " isn’t" : "s aren’t") downloaded and wasn’t searched."
    }

    private func footer(_ result: FolderSearch.Result) -> String {
        var parts: [String] = []
        if result.truncated { parts.append("Showing the first \(FolderSearch.limit) matches. Add words to narrow the search.") }
        if model.skipped > 0 {
            parts.append("\(model.skipped) file\(model.skipped == 1 ? " isn’t" : "s aren’t") downloaded, so \(model.skipped == 1 ? "it wasn’t" : "they weren’t") searched.")
        }
        return parts.joined(separator: " ")
    }

    private func folderRow(_ hit: FolderSearch.Hit) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let heading = hit.heading {
                Text(heading).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(highlighted(hit))
                .font(.callout)
                .lineLimit(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func highlighted(_ hit: FolderSearch.Hit) -> AttributedString {
        var text = AttributedString(hit.snippet)
        if let match = hit.match,
           let lower = AttributedString.Index(match.lowerBound, within: text),
           let upper = AttributedString.Index(match.upperBound, within: text) {
            text[lower..<upper].backgroundColor = Color.orange.opacity(0.35)
            text[lower..<upper].font = .callout.weight(.semibold)
        }
        return text
    }

    @ViewBuilder
    private var noteResults: some View {
        if model.lastQuery != query {
            status("Searching…", progress: true)
        } else if model.notes.isEmpty {
            status("No notes or highlights match")
        } else {
            List {
                ForEach(model.notes) { group in
                    Section(group.title) {
                        ForEach(group.hits) { hit in
                            Button { onNoteHit(hit) } label: { noteRow(hit) }
                                .buttonStyle(.plain)
                                .listRowBackground(Color.clear)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.horizontal, 8, for: .scrollContent)
        }
    }

    private func noteRow(_ hit: FolderSearchModel.NoteHit) -> some View {
        HStack(alignment: .top, spacing: 10) {
            switch hit.kind {
            case "bookmark":
                Image(systemName: "bookmark.fill").foregroundStyle(Color.accentColor)
            default:
                RoundedRectangle(cornerRadius: 2)
                    .fill(HighlightColor(rawValue: hit.color)?.swatch ?? .yellow)
                    .frame(width: 4, height: 36)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(hit.kind == "bookmark" && !hit.note.isEmpty ? hit.note : hit.quote)
                    .font(.callout).lineLimit(3)
                if hit.kind != "bookmark", !hit.note.isEmpty {
                    Text(hit.note).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                if !hit.tags.isEmpty {
                    Text(Tags.format(hit.tags)).font(.caption).foregroundStyle(Color.accentColor)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func status(_ text: String, progress: Bool = false) -> some View {
        HStack(spacing: 10) {
            if progress { ProgressView() }
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 64)
        .padding(.horizontal, 16)
    }
}
