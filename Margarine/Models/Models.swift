import Foundation
import SwiftData

/// A folder the user added to the Library. Margarine only ever reads from it.
@Model
final class LibraryFolder {
    var id: UUID = UUID()
    var name: String = ""
    /// Security-scoped bookmark to the folder. `nil` for the built-in sample folder.
    var bookmark: Data?
    var isSample: Bool = false
    /// An EPUB book added on its own rather than a folder.
    var isBook: Bool = false
    /// The title a book gives itself. `name` stays the file's name: links and exports use that.
    var bookTitle: String?
    var addedAt: Date = Date()
    var lastOpenedAt: Date?
    var lastDocumentPath: String?
    /// That document's title as the reader showed it (front matter or first heading), for the Library.
    var lastDocumentTitle: String?
    /// How far through the whole folder or book the reader is (0...1), for the Library.
    var progress: Double?
    /// Flavour override for every document in the folder (`nil` = detect automatically).
    var flavourOverride: String?

    init(name: String, bookmark: Data?, isSample: Bool = false) {
        self.name = name
        self.bookmark = bookmark
        self.isSample = isSample
    }

    /// Read to its end.
    var isFinished: Bool { (progress ?? 0) >= 0.995 }

    /// What to call it on screen.
    var displayTitle: String { bookTitle ?? name }
}

/// Per-document reading state, keyed by folder + path relative to the folder root.
@Model
final class DocumentState {
    @Attribute(.unique) var key: String = ""
    var folderID: UUID = UUID()
    var path: String = ""
    /// Source line of the block the reader was at (-1 = never opened).
    var line: Int = -1
    /// How far into that block (0...1).
    var frac: Double = 0
    var progress: Double = 0
    var finished: Bool = false
    /// Time spent reading it (see `ReadingClock`).
    var secondsRead: Double = 0
    var lastOpenedAt: Date?
    var flavourOverride: String?
    var repairsEnabled: Bool = true

    init(folderID: UUID, path: String) {
        self.key = DocumentState.key(folderID: folderID, path: path)
        self.folderID = folderID
        self.path = path
    }

    static func key(folderID: UUID, path: String) -> String { "\(folderID.uuidString)|\(path)" }

    var position: ReaderPosition? {
        line >= 0 ? ReaderPosition(line: line, frac: frac) : nil
    }
}

/// A highlight (optionally with a note) or a bookmark. Anchored by quote + context, never by offsets,
/// so it survives the file being edited elsewhere.
@Model
final class Annotation {
    var id: UUID = UUID()
    var folderID: UUID = UUID()
    var path: String = ""
    var kind: String = "highlight"
    var color: String = "yellow"
    var quote: String = ""
    var prefix: String = ""
    var suffix: String = ""
    var line: Int = 0
    var note: String = ""
    var createdAt: Date = Date()
    var modifiedAt: Date = Date()
    /// The reader's own tags, without "#".
    var tags: [String] = []
    /// The paragraph number of its place under its heading (the reader's "¶12"), as last seen when
    /// the document was shown. 0 when unknown.
    var paragraph: Int = 0

    init(folderID: UUID, path: String, color: String, anchor: SelectionAnchor) {
        self.folderID = folderID
        self.path = path
        self.color = color
        self.quote = anchor.quote
        self.prefix = anchor.prefix
        self.suffix = anchor.suffix
        self.line = anchor.line
    }

    var isBookmark: Bool { kind == "bookmark" }
    var isHighlight: Bool { !isBookmark }

    /// Margarine briefly had "pinned notes" (kind "note"). Any still stored become bookmarks labelled
    /// with the note, which is what they were closest to: a marked place with words attached.
    static func retirePointNotes(in context: ModelContext) {
        let descriptor = FetchDescriptor<Annotation>(predicate: #Predicate { $0.kind == "note" })
        guard let notes = try? context.fetch(descriptor), !notes.isEmpty else { return }
        for note in notes {
            note.kind = "bookmark"
            note.color = "yellow"
        }
        try? context.save()
    }

    var dto: AnnotationDTO {
        AnnotationDTO(id: id.uuidString, kind: kind, color: color, quote: quote, prefix: prefix, suffix: suffix, line: line, note: note)
    }
}

// MARK: - Values shared with the reader page

nonisolated struct ReaderPosition: Codable, Equatable, Sendable {
    var line: Int
    var frac: Double
}

nonisolated struct SelectionAnchor: Codable, Sendable {
    var quote: String
    var prefix: String
    var suffix: String
    var line: Int
}

nonisolated struct AnnotationDTO: Codable, Equatable, Sendable {
    var id: String
    var kind: String
    var color: String
    var quote: String
    var prefix: String
    var suffix: String
    var line: Int
    var note: String
}

enum HighlightColor: String, CaseIterable, Identifiable {
    case yellow, green, blue, pink
    var id: String { rawValue }
}

/// Tags typed as "#theme, follow up" → ["theme", "follow-up"]: no "#", no spaces, no repeats.
enum Tags {
    static func parse(_ text: String) -> [String] {
        var out: [String] = []
        for raw in text.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == "#" }) {
            let tag = raw.trimmingCharacters(in: .whitespaces)
                .split(whereSeparator: \.isWhitespace).joined(separator: "-")
            if !tag.isEmpty, !out.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { out.append(tag) }
        }
        return out
    }

    static func format(_ tags: [String]) -> String { tags.map { "#\($0)" }.joined(separator: " ") }
}
