import SwiftUI

// MARK: - Files in the folder

struct NavigatorList: View {
    let nodes: [DocNode]
    let documents: [String]
    let currentPath: String?
    let states: [String: DocumentState]
    /// Front-matter titles to show under file names (only when the reader turned that on).
    var subtitles: [String: String] = [:]
    let onSelect: (String) -> Void

    @State private var query = ""
    @State private var collapsed: Set<String> = []

    var body: some View {
        List {
            if query.isEmpty {
                ForEach(nodes) { node in
                    NodeRows(node: node, currentPath: currentPath, states: states, subtitles: subtitles, collapsed: $collapsed, onSelect: onSelect)
                }
            } else {
                let matches = documents.filter { $0.localizedStandardContains(query) || (subtitles[$0]?.localizedStandardContains(query) ?? false) }
                if matches.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    ForEach(matches, id: \.self) { path in
                        Button { onSelect(path) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(FolderScanner.title(forFileName: (path as NSString).lastPathComponent))
                                    .foregroundStyle(Color.primary)
                                if let subtitle = subtitles[path] {
                                    Text(subtitle)
                                        .font(.footnote)
                                        .foregroundStyle(Color.secondary)
                                        .lineLimit(2)
                                }
                                if path.contains("/") {
                                    Text((path as NSString).deletingLastPathComponent)
                                        .font(.caption)
                                        .foregroundStyle(Color.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a file")
    }
}

private struct NodeRows: View {
    let node: DocNode
    let currentPath: String?
    let states: [String: DocumentState]
    let subtitles: [String: String]
    @Binding var collapsed: Set<String>
    let onSelect: (String) -> Void

    var body: some View {
        if node.isFolder {
            DisclosureGroup(isExpanded: Binding(
                get: { !collapsed.contains(node.id) },
                set: { expanded in if expanded { collapsed.remove(node.id) } else { collapsed.insert(node.id) } }
            )) {
                ForEach(node.children ?? []) { child in
                    NodeRows(node: child, currentPath: currentPath, states: states, subtitles: subtitles, collapsed: $collapsed, onSelect: onSelect)
                }
            } label: {
                Label(node.name, systemImage: "folder")
            }
        } else {
            Button { onSelect(node.id) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(node.title)
                            .foregroundStyle(Color.primary)
                            .fontWeight(node.id == currentPath ? .semibold : .regular)
                        if let subtitle = subtitles[node.id] {
                            Text(subtitle)
                                .font(.footnote)
                                .foregroundStyle(Color.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                    status
                }
            }
            .listRowBackground(node.id == currentPath ? Color.accentColor.opacity(0.12) : nil)
        }
    }

    @ViewBuilder
    private var status: some View {
        if let state = states[node.id] {
            if state.finished {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.secondary)
                    .accessibilityLabel("Read")
            } else if state.line >= 0 {
                Text("\(Int((state.progress * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color.secondary)
                    .accessibilityLabel("In progress")
            }
        }
    }
}

// MARK: - Headings

struct OutlineList: View {
    let headings: [RenderInfo.Heading]
    /// Opens Document info; `nil` when the document has no front matter.
    var onInfo: (() -> Void)? = nil
    let onSelect: (RenderInfo.Heading) -> Void

    var body: some View {
        if headings.isEmpty && onInfo == nil {
            ContentUnavailableView("No headings", systemImage: "list.bullet", description: Text("This document has no headings to jump between."))
        } else {
            let minLevel = headings.map(\.level).min() ?? 1
            List {
                if let onInfo {
                    Button(action: onInfo) {
                        Label("Document info", systemImage: "info.circle")
                            .foregroundStyle(Color.primary)
                    }
                }
                ForEach(headings, id: \.self) { heading in
                    Button { onSelect(heading) } label: {
                        Text(heading.text)
                            .foregroundStyle(Color.primary)
                            .fontWeight(heading.level == minLevel ? .semibold : .regular)
                            .padding(.leading, CGFloat(heading.level - minLevel) * 14)
                    }
                }
                if headings.isEmpty {
                    Text("This document has no headings.")
                        .foregroundStyle(Color.secondary)
                }
            }
            .listStyle(.plain)
        }
    }
}

// MARK: - Document info

/// Everything in the document's front matter, with a choice per field of whether the title block
/// shows it. The choices are global, so they carry over to the next document.
struct DocumentInfoSheet: View {
    let meta: DocumentMeta?

    @Environment(SettingsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var showRaw = false

    var body: some View {
        NavigationStack {
            Group {
                if let meta, !meta.raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    form(meta)
                } else {
                    ContentUnavailableView {
                        Label("No front matter", systemImage: "doc.text")
                    } description: {
                        Text("This document doesn’t start with a metadata block between --- lines, so there are no details to show.")
                    }
                }
            }
            .navigationTitle("Document info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func form(_ meta: DocumentMeta) -> some View {
        @Bindable var store = store
        let pageFields = Array(meta.fields.filter(\.page).enumerated())
        let otherFields = Array(meta.fields.filter { !$0.page }.enumerated())
        return Form {
            Section {
                Toggle("Show title block", isOn: $store.documentPrefs.showTitleBlock)
                if !store.documentPrefs.fieldVisibility.isEmpty {
                    Button("Reset fields to defaults") { store.documentPrefs.fieldVisibility = [:] }
                        .disabled(!store.documentPrefs.showTitleBlock)
                }
            } footer: {
                Text("Applies to every document. Tap the title block on the page to come back here.")
            }

            if !pageFields.isEmpty {
                Section {
                    ForEach(pageFields, id: \.offset) { _, field in
                        Toggle(isOn: visibility(field)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(field.label).font(.subheadline.weight(.semibold))
                                Text(field.display)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(4)
                            }
                        }
                    }
                } header: {
                    Text("On the page")
                } footer: {
                    Text("Your choices carry over to every document with these fields.")
                }
                .disabled(!store.documentPrefs.showTitleBlock)
            }

            if !otherFields.isEmpty {
                Section {
                    ForEach(otherFields, id: \.offset) { _, field in
                        LabeledContent(field.label) {
                            Text(field.display).multilineTextAlignment(.trailing).lineLimit(4)
                        }
                    }
                } header: {
                    Text("Other details")
                } footer: {
                    if meta.lang != nil || meta.dir != nil {
                        Text("The language sets hyphenation, and the text direction sets which way lines run.")
                    }
                }
            }

            Section {
                DisclosureGroup("As written in the file", isExpanded: $showRaw) {
                    Text(meta.raw)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } footer: {
                if meta.partial {
                    Text("Some lines couldn’t be read as fields. They’re shown here as written.")
                }
            }
        }
    }

    private func visibility(_ field: DocumentMeta.Field) -> Binding<Bool> {
        Binding(
            get: { store.documentPrefs.isShown(field) },
            set: { store.documentPrefs.fieldVisibility[field.id] = $0 }
        )
    }
}

// MARK: - Highlights

struct AnnotationsList: View {
    let annotations: [Annotation]
    let unattached: Set<UUID>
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

    var body: some View {
        if annotations.isEmpty {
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
        } else {
            List {
                let attached = annotations.filter { !unattached.contains($0.id) }
                let bookmarks = attached.filter(\.isBookmark)
                let highlights = attached.filter { !$0.isBookmark }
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
            .confirmationDialog(
                pendingDelete.map { "Delete \($0.isBookmark ? "bookmark" : "highlight") “\(AnnotationsList.excerpt($0))”?" } ?? "",
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                titleVisibility: .visible,
                presenting: pendingDelete
            ) { annotation in
                Button(annotation.isBookmark ? "Delete bookmark" : "Delete highlight", role: .destructive) {
                    onDelete(annotation)
                }
            } message: { annotation in
                Text(annotation.isBookmark || annotation.note.isEmpty
                     ? "This can’t be undone."
                     : "Its note is deleted too. This can’t be undone.")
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
            }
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

/// Export highlights from the current document or the whole folder, as Markdown or JSON.
struct ExportMenu: View {
    let hasDocumentAnnotations: Bool
    let onExport: (AnnotationExport.Scope, ExportFormat) -> Void

    var body: some View {
        Menu {
            Section("This Document") {
                formatButtons(.document)
            }
            .disabled(!hasDocumentAnnotations)
            Section("Whole Folder") {
                formatButtons(.folder)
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
            Text("Every detail, for backup")
            Image(systemName: "curlybraces")
        }
    }
}

/// Find in page, at the bottom of the reader (it rides up with the keyboard).
struct FindBar: View {
    @Binding var query: String
    let count: Int
    let index: Int
    let hasMore: Bool
    let onStep: (Int) -> Void
    let onDone: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find in page", text: $query)
                    .textFieldStyle(.plain)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($focused)
                    .onSubmit { focused = false } // put the keyboard away to see the page
                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text(status)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.06), in: Capsule())

            Button { onStep(-1) } label: {
                Image(systemName: "chevron.up").frame(width: 44, height: 44)
            }
            .disabled(count == 0)
            .keyboardShortcut("g", modifiers: [.command, .shift])
            .accessibilityLabel("Previous match")
            Button { onStep(1) } label: {
                Image(systemName: "chevron.down").frame(width: 44, height: 44)
            }
            .disabled(count == 0)
            .keyboardShortcut("g", modifiers: .command)
            .accessibilityLabel("Next match")
            Button("Done", action: onDone)
                .fontWeight(.semibold)
                .frame(minHeight: 44)
                .padding(.horizontal, 6)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.leading, 6)
        .padding(.trailing, 4)
        .padding(.vertical, 2)
        .glassEffect(.regular, in: .capsule)
        .onAppear { focused = true }
    }

    private var status: String {
        guard count > 0 else { return "No matches" }
        return "\(index + 1) of \(count)\(hasMore ? "+" : "")"
    }
}

/// Shown while text is selected.
struct HighlightBar: View {
    let onColor: (HighlightColor) -> Void
    let onNote: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(HighlightColor.allCases) { color in
                Button { onColor(color) } label: {
                    Circle().fill(color.swatch).frame(width: 28, height: 28)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Highlight \(color.label)")
            }
            Divider().frame(height: 24).padding(.horizontal, 8)
            Button(action: onNote) {
                Label("Add note", systemImage: "note.text.badge.plus")
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .glassEffect(.regular, in: .capsule)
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
    @FocusState private var noteFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(annotation.quote)
                        .font(.body)
                        .padding(.vertical, 4)
                        .listRowBackground(annotation.isBookmark
                            ? nil
                            : (HighlightColor(rawValue: annotation.color)?.swatch ?? .yellow).opacity(0.18))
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
        .onAppear { if focusNote { noteFocused = true } }
        .onDisappear(perform: onSave)
    }

    private var noun: String { annotation.isBookmark ? "Bookmark" : "Highlight" }

    private var deleteMessage: String {
        annotation.isBookmark || annotation.note.isEmpty
            ? "This can’t be undone."
            : "Its note is deleted too. This can’t be undone."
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

// MARK: - Reading settings

/// The five reading themes as swatches, each showing its own text colour.
struct ThemePicker: View {
    @Binding var theme: ReaderSettings.Theme
    var font: ReaderSettings.Font

    var body: some View {
        HStack(spacing: 4) {
            ForEach(ReaderSettings.Theme.allCases) { option in
                let selected = theme == option
                Button { theme = option } label: {
                    VStack(spacing: 6) {
                        Circle()
                            .fill(option == .system
                                  ? AnyShapeStyle(LinearGradient(colors: [ReaderSettings.Theme.light.background, ReaderSettings.Theme.dark.background],
                                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                                  : AnyShapeStyle(option.background))
                            .frame(width: 44, height: 44)
                            .overlay {
                                Text("Aa")
                                    .font(.system(size: 15, weight: .medium, design: font.design))
                                    .foregroundStyle(option == .system ? Color.primary : option.foreground)
                            }
                            .overlay(Circle().strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.3),
                                                           lineWidth: selected ? 2.5 : 1))
                        Text(option.label)
                            .font(.caption)
                            .foregroundStyle(selected ? Color.primary : Color.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(option.label) theme")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// Every reading option, as a form. Used from Settings.
struct ReadingOptionsForm: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Theme") {
                ThemePicker(theme: $store.settings.theme, font: store.settings.font)
                    .padding(.vertical, 4)
            }
            Section("Text") {
                Picker("Font", selection: $store.settings.font) {
                    ForEach(ReaderSettings.Font.allCases) { Text($0.label).tag($0) }
                }
                Stepper(value: $store.settings.size, in: 14...30, step: 1) {
                    LabeledContent("Size", value: "\(Int(store.settings.size)) pt")
                }
            }
            ReadingLayoutRows()
        }
    }
}

/// Spacing, measure and layout: shared by the Format panel and Settings.
private struct ReadingLayoutRows: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Section("Layout") {
            Picker("Reading mode", selection: $store.settings.mode) {
                ForEach(ReaderSettings.Mode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if store.settings.mode == .paged {
                Toggle("Two pages on wide screens", isOn: $store.settings.spread)
            }
            VStack(alignment: .leading) {
                LabeledContent("Line spacing", value: String(format: "%.2f", store.settings.lineHeight))
                Slider(value: $store.settings.lineHeight, in: 1.2...2.0, step: 0.05)
                    .accessibilityLabel("Line spacing")
            }
            VStack(alignment: .leading) {
                LabeledContent("Line length", value: "\(Int(store.settings.measure)) characters")
                Slider(value: $store.settings.measure, in: 40...100, step: 2)
                    .accessibilityLabel("Line length")
            }
            Toggle("Justify text", isOn: $store.settings.justify)
        }
        Section {
            Toggle("Title block", isOn: $store.documentPrefs.showTitleBlock)
        } header: {
            Text("Front matter")
        } footer: {
            Text("Shows the title, author, date and tags from a document’s front matter at the top of the page.")
        }
    }
}

/// The Aa panel in the reader: a short sheet that leaves the page visible and live above it, like a
/// book's display settings. The most-used controls fit the short height; drag up for the rest.
struct FormatPanel: View {
    /// Height of the short detent: the rows above the divider fit in it.
    static let compactHeight: CGFloat = 352

    @Environment(SettingsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var brightness: Double = 0.5

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                Section {
                    // Brightness
                    HStack(spacing: 12) {
                        Image(systemName: "sun.min").foregroundStyle(.secondary)
                        Slider(value: Binding(get: { brightness }, set: { value in
                            brightness = value
                            ScreenBrightness.set(value)
                        }), in: 0...1)
                        .accessibilityLabel("Brightness")
                        Image(systemName: "sun.max").foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)

                    // Size and font
                    HStack(spacing: 10) {
                        HStack(spacing: 0) {
                            Button { step(-1) } label: {
                                Image(systemName: "textformat.size.smaller")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .disabled(store.settings.size <= 14)
                            .accessibilityLabel("Smaller text")
                            Text("\(Int(store.settings.size))")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 28)
                                .accessibilityHidden(true)
                            Button { step(1) } label: {
                                Image(systemName: "textformat.size.larger")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .disabled(store.settings.size >= 30)
                            .accessibilityLabel("Larger text")
                        }
                        .buttonStyle(.borderless)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                        .accessibilityElement(children: .contain)
                        .accessibilityValue("\(Int(store.settings.size)) points")

                        Menu {
                            Picker("Font", selection: $store.settings.font) {
                                ForEach(ReaderSettings.Font.allCases) { font in
                                    Text(font.label).font(.system(.body, design: font.design)).tag(font)
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(store.settings.font.label)
                                    .font(.system(.body, design: store.settings.font.design))
                                Image(systemName: "chevron.up.chevron.down").font(.caption)
                            }
                            .foregroundStyle(Color.primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                        .accessibilityLabel("Font: \(store.settings.font.label)")
                    }

                    ThemePicker(theme: $store.settings.theme, font: store.settings.font)
                        .padding(.vertical, 2)
                }
                .listRowSeparator(.hidden)

                ReadingLayoutRows()
            }
            .contentMargins(.top, 0, for: .scrollContent)
            .navigationTitle("Format")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear { brightness = ScreenBrightness.current ?? brightness }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification)) { _ in
            if let value = ScreenBrightness.current { brightness = value }
        }
    }

    private func step(_ delta: Double) {
        store.settings.size = min(30, max(14, store.settings.size + delta))
    }
}

/// The display's brightness, as the system's own slider sets it.
enum ScreenBrightness {
    private static var screen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.screen
    }

    static var current: Double? { screen.map { Double($0.brightness) } }

    static func set(_ value: Double) { screen?.brightness = CGFloat(min(1, max(0, value))) }
}

// MARK: - Flavour

struct FlavourSheet: View {
    let info: RenderInfo
    @State var documentChoice: String
    @State var folderChoice: String
    @State var repairsEnabled: Bool
    let onApply: (_ document: String, _ folder: String, _ repairs: Bool) -> Void
    let onGoToLine: (Int) -> Void

    @Environment(\.dismiss) private var dismiss

    private static let options: [(id: String, name: String)] = [
        ("auto", "Automatic"),
        ("gfm", "GitHub Markdown"),
        ("obsidian", "Obsidian"),
        ("chat", "AI chat export"),
        ("commonmark", "CommonMark (strict)"),
    ]

    private static func repairTitle(_ kind: String) -> String {
        switch kind {
        case "unclosed-fence": "Unclosed code block"
        case "heading-space": "Heading without a space"
        case "link-case": "Link capitalisation"
        default: "Fix"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Reading as", value: info.flavourName)
                    if info.choice == "auto" {
                        ForEach(info.reasons, id: \.self) { reason in
                            Label(reason, systemImage: "checkmark")
                                .font(.footnote)
                                .foregroundStyle(Color.secondary)
                        }
                    }
                } footer: {
                    Text(info.choice == "auto"
                         ? "Detected automatically\(info.confidence == "strong" ? " with high confidence" : info.confidence == "likely" ? "" : " (no specific signs found)")."
                         : "Set by you. Automatic detection suggests \(Self.name(info.detected)).")
                }

                Section {
                    Picker("This document", selection: $documentChoice) {
                        ForEach(Self.options, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    Picker("Whole folder", selection: $folderChoice) {
                        ForEach(Self.options, id: \.id) { Text($0.name).tag($0.id) }
                    }
                } footer: {
                    Text("The folder setting applies to documents that don’t have their own.")
                }

                Section {
                    Toggle("Fix minor Markdown mistakes", isOn: $repairsEnabled)
                    ForEach(info.repairs, id: \.self) { repair in
                        Button { onGoToLine(repair.line) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(Self.repairTitle(repair.kind)).font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text("Line \(repair.line + 1)").font(.caption.monospacedDigit()).foregroundStyle(Color.secondary)
                                }
                                Text(repair.detail).font(.footnote).foregroundStyle(Color.secondary)
                            }
                            .foregroundStyle(Color.primary)
                        }
                    }
                } footer: {
                    Text(info.repairs.isEmpty
                         ? "No fixes were needed for this document."
                         : "Fixes only change how the document is displayed. Your file is never modified.")
                }
            }
            .navigationTitle("Markdown Flavour")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onApply(documentChoice, folderChoice, repairsEnabled)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private static func name(_ id: String) -> String {
        options.first { $0.id == id }?.name ?? id
    }
}
