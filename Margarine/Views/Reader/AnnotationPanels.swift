import SwiftUI

// MARK: - Highlights

struct AnnotationsList: View {
    /// Which marks the list shows: the Contents panel has a tab for each kind.
    enum Show { case all, bookmarks, highlights }

    let annotations: [Annotation]
    let unattached: Set<UUID>
    var show: Show = .all
    /// Offered in the empty state; `nil` when no document is open.
    var onBookmarkPage: (() -> Void)? = nil
    let onSelect: (Annotation) -> Void
    let onEdit: (Annotation) -> Void
    let onRename: (Annotation, String) -> Void
    let onDelete: (Annotation) -> Void

    @State private var pendingDelete: Annotation?
    @State private var renamingID: UUID?
    @State private var draft = ""
    @FocusState private var renameFocused: Bool

    private var shown: [Annotation] {
        switch show {
        case .all: annotations
        case .bookmarks: annotations.filter(\.isBookmark)
        case .highlights: annotations.filter { !$0.isBookmark }
        }
    }

    var body: some View {
        let annotations = shown
        if annotations.isEmpty {
            switch show {
            case .bookmarks:
                ContentUnavailableView {
                    Label("No bookmarks here", systemImage: "bookmark")
                } description: {
                    Text("Bookmark a page to come back to it.")
                } actions: {
                    if let onBookmarkPage {
                        Button("Bookmark This Page", systemImage: "bookmark", action: onBookmarkPage)
                            .buttonStyle(.bordered)
                    }
                }
            case .highlights:
                ContentUnavailableView("No highlights here", systemImage: "highlighter",
                                       description: Text("Select some text, then choose a colour to highlight it."))
            case .all:
                ContentUnavailableView {
                    Label("Nothing marked yet", systemImage: "bookmark")
                } description: {
                    Text("Select text to highlight it, or bookmark a page to come back to it.")
                } actions: {
                    if let onBookmarkPage {
                        Button("Bookmark this page", systemImage: "bookmark", action: onBookmarkPage)
                            .buttonStyle(.bordered)
                    }
                }
            }
        } else {
            List {
                let attached = annotations.filter { !unattached.contains($0.id) }
                let bookmarks = attached.filter(\.isBookmark)
                let highlights = attached.filter(\.isHighlight)
                let lost = annotations.filter { unattached.contains($0.id) }
                if !bookmarks.isEmpty {
                    Section("Bookmarks") {
                        ForEach(bookmarks) { row($0, attached: true) }
                    }
                }
                if !highlights.isEmpty {
                    Section {
                        ForEach(highlights) { row($0, attached: true) }
                    } header: {
                        if !bookmarks.isEmpty { Text("Highlights") }
                    }
                }
                if !lost.isEmpty {
                    Section {
                        ForEach(lost) { row($0, attached: false) }
                    } header: {
                        Text("Unattached")
                    } footer: {
                        Text("The file changed and these passages can’t be found any more. They’re kept so nothing is lost.")
                    }
                }
            }
            .listStyle(.insetGrouped)
            // Closing the sheet mid-rename keeps what was typed, as leaving the field does.
            .onDisappear {
                if let id = renamingID, let annotation = annotations.first(where: { $0.id == id }) {
                    commitRename(annotation)
                }
            }
            .confirmationDialog(
                pendingDelete.map { "Delete \($0.noun.lowercased()) “\(AnnotationsList.excerpt($0))”?" } ?? "",
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                titleVisibility: .visible,
                presenting: pendingDelete
            ) { annotation in
                Button("Delete \(annotation.noun.lowercased())", role: .destructive) {
                    onDelete(annotation)
                }
            } message: { annotation in
                Text(annotation.deleteMessage)
            }
        }
    }

    /// The opening words of what was marked, for confirmations.
    static func excerpt(_ annotation: Annotation) -> String {
        let text = annotation.isBookmark && !annotation.note.isEmpty ? annotation.note : annotation.quote
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard flat.count > 40 else { return flat }
        let cut = flat.prefix(40)
        let word = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return word + "…"
    }

    @ViewBuilder
    private func row(_ annotation: Annotation, attached: Bool) -> some View {
        if renamingID == annotation.id {
            renameRow(annotation)
        } else {
            Button {
                if attached { onSelect(annotation) } else { onEdit(annotation) }
            } label: {
                if annotation.isBookmark {
                    bookmarkLabel(annotation)
                } else {
                    highlightLabel(annotation)
                }
            }
            .swipeActions {
                Button(role: .destructive) { pendingDelete = annotation } label: { Label("Delete", systemImage: "trash") }
                if annotation.isBookmark && attached {
                    Button { startRename(annotation) } label: { Label("Rename", systemImage: "pencil") }
                } else {
                    Button { onEdit(annotation) } label: { Label("Edit", systemImage: "pencil") }
                }
            }
        }
    }

    /// The label is edited in place: same font, same row, nothing below it moves.
    private func renameRow(_ annotation: Annotation) -> some View {
        bookmarkLabel(annotation, editing: true)
            .onChange(of: renameFocused) { _, focused in
                if !focused { commitRename(annotation) }
            }
            .onAppear { renameFocused = true }
    }

    private func bookmarkLabel(_ annotation: Annotation, editing: Bool = false) -> some View {
        // A bookmark's note is its label; without one, the page's opening words stand in.
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Group {
                    if editing {
                        TextField("Add a label", text: $draft, axis: .vertical)
                            .focused($renameFocused)
                            .submitLabel(.done)
                            .onSubmit { commitRename(annotation) }
                            .onChange(of: draft) { _, value in
                                // Return ends the edit (a vertical field would otherwise add a line).
                                if value.contains("\n") {
                                    draft = value.replacingOccurrences(of: "\n", with: "")
                                    commitRename(annotation)
                                }
                            }
                    } else {
                        Text(annotation.note.isEmpty ? annotation.quote : annotation.note)
                    }
                }
                .font(.callout)
                .foregroundStyle(Color.primary)
                .lineLimit(2)
                if !annotation.note.isEmpty {
                    Text(annotation.quote)
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)
                        .lineLimit(2)
                }
            }
        } icon: {
            Image(systemName: "bookmark.fill").foregroundStyle(Color.accentColor)
        }
    }

    private func highlightLabel(_ annotation: Annotation) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(HighlightColor(rawValue: annotation.color)?.swatch ?? .yellow)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 4) {
                Text(annotation.quote)
                    .font(.callout)
                    .foregroundStyle(Color.primary)
                    .lineLimit(4)
                if !annotation.note.isEmpty {
                    Text(annotation.note)
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)
                        .lineLimit(3)
                }
                tagLine(annotation)
            }
        }
    }

    @ViewBuilder
    private func tagLine(_ annotation: Annotation) -> some View {
        if !annotation.tags.isEmpty {
            Text(Tags.format(annotation.tags))
                .font(.caption)
                .foregroundStyle(Color.accentColor)
                .lineLimit(1)
        }
    }

    private func startRename(_ annotation: Annotation) {
        draft = annotation.note
        renamingID = annotation.id
    }

    private func commitRename(_ annotation: Annotation) {
        guard renamingID == annotation.id else { return }
        renamingID = nil
        renameFocused = false
        let label = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if label != annotation.note { onRename(annotation, label) }
    }
}

extension HighlightColor {
    var swatch: Color {
        switch self {
        case .yellow: Color(red: 0.98, green: 0.80, blue: 0.25)
        case .green: Color(red: 0.42, green: 0.76, blue: 0.45)
        case .blue: Color(red: 0.40, green: 0.62, blue: 0.98)
        case .pink: Color(red: 0.96, green: 0.45, blue: 0.64)
        }
    }

    var label: String { rawValue.capitalized }
}

/// Export highlights from the current document or the whole folder (Markdown, JSON or Web
/// Annotation), choose how Markdown is grouped, or import an earlier JSON export.
struct ExportMenu: View {
    let hasDocumentAnnotations: Bool
    let onExport: (AnnotationExport.Scope, ExportFormat) -> Void
    let onImport: () -> Void

    @AppStorage("exportGrouping") private var grouping: AnnotationExport.Grouping = .heading

    var body: some View {
        Menu {
            Section("This Document") {
                formatButtons(.document)
            }
            .disabled(!hasDocumentAnnotations)
            Section("Whole Folder") {
                formatButtons(.folder)
            }
            Section {
                Picker(selection: $grouping) {
                    ForEach(AnnotationExport.Grouping.allCases, id: \.self) { Text($0.label).tag($0) }
                } label: {
                    Text("Group Markdown")
                    Text(grouping.label)
                    Image(systemName: "list.bullet.indent")
                }
                .pickerStyle(.menu)
                Button { onImport() } label: {
                    Text("Import…")
                    Text("From a JSON export")
                    Image(systemName: "square.and.arrow.down")
                }
            }
        } label: {
            Label("Export", systemImage: "square.and.arrow.up")
        }
    }

    @ViewBuilder
    private func formatButtons(_ scope: AnnotationExport.Scope) -> some View {
        // Title, subtitle and icon as separate views: menus show the second Text as a subtitle.
        Button { onExport(scope, .markdown) } label: {
            Text("Markdown")
            Text("To read or share")
            Image(systemName: "doc.richtext")
        }
        Button { onExport(scope, .json) } label: {
            Text("JSON")
            Text("Every detail, for backup and import")
            Image(systemName: "curlybraces")
        }
        Button { onExport(scope, .webAnnotation) } label: {
            Text("Web Annotation")
            Text("W3C standard JSON, for other tools")
            Image(systemName: "globe")
        }
    }
}

/// Find in page, at the bottom of the reader (it rides up with the keyboard).
struct HighlightBar: View {
    let onColor: (HighlightColor) -> Void
    let onNote: () -> Void

    var body: some View {
        // Words where they fit; icons alone on a narrow screen (the Duo's cover).
        ViewThatFits(in: .horizontal) {
            bar(labelled: true)
            bar(labelled: false)
        }
    }

    private func bar(labelled: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(HighlightColor.allCases) { color in
                Button { onColor(color) } label: {
                    Circle().fill(color.swatch).frame(width: 28, height: 28)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Highlight \(color.label)")
            }
            Divider().frame(height: 24).padding(.horizontal, 6)
            action("Add note", systemImage: "note.text.badge.plus", labelled: labelled, perform: onNote)
                .accessibilityHint("Highlights the selection and adds a note to it")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
        .glassEffect(.regular, in: .capsule)
        .fixedSize()
    }

    private func action(_ title: String, systemImage: String, labelled: Bool, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Group {
                if labelled {
                    Label(title, systemImage: systemImage).padding(.horizontal, 6)
                } else {
                    Image(systemName: systemImage).frame(width: 44)
                }
            }
            .font(.subheadline.weight(.medium))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }
}

struct AnnotationEditor: View {
    @Bindable var annotation: Annotation
    /// True when the reader chose "Note", so the keyboard comes straight up.
    var focusNote = false
    let onSave: () -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @State private var tagText = ""
    @FocusState private var noteFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(annotation.quote)
                        .padding(.vertical, 4)
                        .listRowBackground(annotation.isHighlight
                            ? (HighlightColor(rawValue: annotation.color)?.swatch ?? .yellow).opacity(0.18)
                            : nil)
                }
                if annotation.isBookmark {
                    Section("Label") {
                        TextField("Add a label", text: $annotation.note, axis: .vertical)
                            .lineLimit(1...3)
                            .focused($noteFocused)
                    }
                } else {
                    highlightSections
                }
                if !annotation.isBookmark {
                    Section {
                        TextField("#theme, follow-up", text: $tagText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onSubmit(commitTags)
                    } header: {
                        Text("Tags")
                    } footer: {
                        Text("Separate tags with commas. Exports can group by tag.")
                    }
                }
                Section {
                    Button("Delete \(noun.lowercased())", role: .destructive) { confirmDelete = true }
                }
            }
            .navigationTitle(noun)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Delete \(noun.lowercased()) “\(AnnotationsList.excerpt(annotation))”?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete \(noun.lowercased())", role: .destructive, action: onDelete)
            } message: {
                Text(deleteMessage)
            }
        }
        .onAppear {
            tagText = annotation.tags.joined(separator: ", ")
            if focusNote { noteFocused = true }
        }
        .onDisappear {
            commitTags()
            onSave()
        }
    }

    private var noun: String { annotation.noun }

    private var deleteMessage: String { annotation.deleteMessage }

    private func commitTags() {
        let tags = Tags.parse(tagText)
        if tags != annotation.tags { annotation.tags = tags }
    }

    @ViewBuilder
    private var highlightSections: some View {
        Section("Colour") {
            HStack(spacing: 18) {
                ForEach(HighlightColor.allCases) { color in
                    Button { annotation.color = color.rawValue } label: {
                        Circle()
                            .fill(color.swatch)
                            .frame(width: 30, height: 30)
                            .overlay {
                                if annotation.color == color.rawValue {
                                    Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(color.label)
                    .accessibilityAddTraits(annotation.color == color.rawValue ? .isSelected : [])
                }
            }
        }
        Section("Note") {
            TextField("Add a note", text: $annotation.note, axis: .vertical)
                .lineLimit(3...10)
                .focused($noteFocused)
        }
    }
}

extension Annotation {
    /// "Bookmark" or "Highlight", for titles and confirmations.
    var noun: String { isBookmark ? "Bookmark" : "Highlight" }

    var deleteMessage: String {
        isHighlight && !note.isEmpty ? "Its note is deleted too. This can’t be undone." : "This can’t be undone."
    }
}
