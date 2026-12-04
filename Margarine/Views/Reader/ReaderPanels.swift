import SwiftUI

// MARK: - Files in the folder

struct NavigatorList: View {
    let nodes: [DocNode]
    let documents: [String]
    let currentPath: String?
    let states: [String: DocumentState]
    let onSelect: (String) -> Void

    @State private var query = ""
    @State private var collapsed: Set<String> = []

    var body: some View {
        List {
            if query.isEmpty {
                ForEach(nodes) { node in
                    NodeRows(node: node, currentPath: currentPath, states: states, collapsed: $collapsed, onSelect: onSelect)
                }
            } else {
                let matches = documents.filter { $0.localizedStandardContains(query) }
                if matches.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    ForEach(matches, id: \.self) { path in
                        Button { onSelect(path) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(FolderScanner.title(forFileName: (path as NSString).lastPathComponent))
                                    .foregroundStyle(Color.primary)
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
    @Binding var collapsed: Set<String>
    let onSelect: (String) -> Void

    var body: some View {
        if node.isFolder {
            DisclosureGroup(isExpanded: Binding(
                get: { !collapsed.contains(node.id) },
                set: { expanded in if expanded { collapsed.remove(node.id) } else { collapsed.insert(node.id) } }
            )) {
                ForEach(node.children ?? []) { child in
                    NodeRows(node: child, currentPath: currentPath, states: states, collapsed: $collapsed, onSelect: onSelect)
                }
            } label: {
                Label(node.name, systemImage: "folder")
            }
        } else {
            Button { onSelect(node.id) } label: {
                HStack {
                    Text(node.title)
                        .foregroundStyle(Color.primary)
                        .fontWeight(node.id == currentPath ? .semibold : .regular)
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
    let onSelect: (RenderInfo.Heading) -> Void

    var body: some View {
        if headings.isEmpty {
            ContentUnavailableView("No Headings", systemImage: "list.bullet", description: Text("This document has no headings to jump between."))
        } else {
            let minLevel = headings.map(\.level).min() ?? 1
            List(headings, id: \.self) { heading in
                Button { onSelect(heading) } label: {
                    Text(heading.text)
                        .foregroundStyle(Color.primary)
                        .fontWeight(heading.level == minLevel ? .semibold : .regular)
                        .padding(.leading, CGFloat(heading.level - minLevel) * 14)
                }
            }
            .listStyle(.plain)
        }
    }
}

// MARK: - Highlights

struct AnnotationsList: View {
    let annotations: [Annotation]
    let unattached: Set<UUID>
    let onSelect: (Annotation) -> Void
    let onEdit: (Annotation) -> Void
    let onDelete: (Annotation) -> Void

    var body: some View {
        if annotations.isEmpty {
            ContentUnavailableView("Nothing Marked Yet", systemImage: "bookmark",
                                   description: Text("Select text to highlight it, or tap the bookmark button to mark your place."))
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
        }
    }

    private func row(_ annotation: Annotation, attached: Bool) -> some View {
        Button {
            if attached { onSelect(annotation) } else { onEdit(annotation) }
        } label: {
            if annotation.isBookmark {
                // A bookmark's note is its label; without one, the block's opening words stand in.
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(annotation.note.isEmpty ? annotation.quote : annotation.note)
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
            } else {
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
        }
        .swipeActions {
            Button(role: .destructive) { onDelete(annotation) } label: { Label("Delete", systemImage: "trash") }
            Button { onEdit(annotation) } label: { Label("Edit", systemImage: "pencil") }
        }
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
        HStack(spacing: 6) {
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
                Image(systemName: "chevron.up").frame(width: 34, height: 34)
            }
            .disabled(count == 0)
            .accessibilityLabel("Previous match")
            Button { onStep(1) } label: {
                Image(systemName: "chevron.down").frame(width: 34, height: 34)
            }
            .disabled(count == 0)
            .accessibilityLabel("Next match")
            Button("Done", action: onDone)
                .fontWeight(.semibold)
                .padding(.trailing, 4)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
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
        HStack(spacing: 14) {
            ForEach(HighlightColor.allCases) { color in
                Button { onColor(color) } label: {
                    Circle().fill(color.swatch).frame(width: 28, height: 28)
                }
                .accessibilityLabel("Highlight \(color.label)")
            }
            Divider().frame(height: 24)
            Button(action: onNote) {
                Label("Note", systemImage: "note.text.badge.plus")
                    .font(.subheadline.weight(.medium))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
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
                    Button("Delete \(noun)", role: .destructive) { confirmDelete = true }
                }
            }
            .navigationTitle(noun)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Delete this \(noun.lowercased())?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete \(noun)", role: .destructive, action: onDelete)
            } message: {
                Text(deleteMessage)
            }
        }
        .onAppear { if focusNote { noteFocused = true } }
        .onDisappear(perform: onSave)
    }

    private var noun: String { annotation.isBookmark ? "Bookmark" : "Highlight" }

    private var deleteMessage: String {
        if annotation.isBookmark { return "The bookmark will be removed." }
        return annotation.note.isEmpty ? "The highlight will be removed." : "The highlight and its note will be removed."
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

struct ReaderSettingsSheet: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                Section {
                    Picker("Layout", selection: $store.settings.mode) {
                        ForEach(ReaderSettings.Mode.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if store.settings.mode == .paged {
                        Toggle("Two pages on wide screens", isOn: $store.settings.spread)
                    }
                }

                Section("Theme") {
                    HStack(spacing: 10) {
                        ForEach(ReaderSettings.Theme.allCases) { theme in
                            Button { store.settings.theme = theme } label: {
                                VStack(spacing: 6) {
                                    Circle()
                                        .fill(theme == .system ? AnyShapeStyle(LinearGradient(colors: [ReaderSettings.Theme.light.background, ReaderSettings.Theme.dark.background], startPoint: .topLeading, endPoint: .bottomTrailing)) : AnyShapeStyle(theme.background))
                                        .frame(width: 36, height: 36)
                                        .overlay(Circle().strokeBorder(store.settings.theme == theme ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: store.settings.theme == theme ? 2.5 : 1))
                                    Text(theme.label).font(.caption2)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(store.settings.theme == theme ? .isSelected : [])
                        }
                    }
                }

                Section("Text") {
                    Picker("Font", selection: $store.settings.font) {
                        ForEach(ReaderSettings.Font.allCases) { font in
                            Text(font.label).tag(font)
                        }
                    }
                    Stepper(value: $store.settings.size, in: 14...30, step: 1) {
                        LabeledContent("Size", value: "\(Int(store.settings.size)) pt")
                    }
                    VStack(alignment: .leading) {
                        LabeledContent("Line spacing", value: String(format: "%.2f", store.settings.lineHeight))
                        Slider(value: $store.settings.lineHeight, in: 1.2...2.0, step: 0.05)
                    }
                    VStack(alignment: .leading) {
                        LabeledContent("Line length", value: "\(Int(store.settings.measure)) characters")
                        Slider(value: $store.settings.measure, in: 40...100, step: 2)
                    }
                    Toggle("Justify text", isOn: $store.settings.justify)
                }
            }
            .navigationTitle("Reading")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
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
