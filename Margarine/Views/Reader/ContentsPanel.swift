import SwiftUI

enum PanelTab: String, CaseIterable, Identifiable {
    case contents, bookmarks, highlights
    var id: String { rawValue }
    var label: String {
        switch self {
        case .contents: "Contents"
        case .bookmarks: "Bookmarks"
        case .highlights: "Highlights"
        }
    }
}

/// Contents, bookmarks and highlights in one place: a sheet on a narrow screen, the side panel on a
/// wide one. The header names the book or folder; the trailing slot holds whatever the open tab
/// needs (the export menu beside bookmarks and highlights).
struct ContentsPanel<Marks: View, Trailing: View>: View {
    @Binding var tab: PanelTab
    let title: String
    var subtitle: String? = nil
    let contents: ContentsList
    @ViewBuilder let marks: (PanelTab) -> Marks
    @ViewBuilder let trailing: (PanelTab) -> Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(.title3, design: .serif).weight(.semibold))
                        .lineLimit(2)
                    if let subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                trailing(tab)
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 12)

            Picker("Show", selection: $tab) {
                ForEach(PanelTab.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            switch tab {
            case .contents: contents
            case .bookmarks, .highlights: marks(tab)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - The contents tree

struct ContentsList: View {
    let nodes: [ContentsNode]
    /// Every document in reading order, to place files the contents don't list.
    let documents: [String]
    let currentPath: String?
    /// The reading position's source line and heading, to mark the section being read.
    let currentLine: Int?
    let currentHeading: String?
    /// The open document's headings as the page drew them; other files' come from `headings`.
    let liveHeadings: [MarkdownOutline.Heading]?
    let headings: [String: [MarkdownOutline.Heading]]
    let finished: Set<String>
    /// Opens Document info for the open document; nil when it has no front matter.
    var onInfo: (() -> Void)? = nil
    let onSelect: (ContentsNode) -> Void
    /// Search the full text for what was typed in the contents' search field.
    let onSearchText: (String) -> Void

    @State private var query = ""
    @State private var expanded: Set<String> = []
    @State private var prepared = false

    private struct Row: Identifiable {
        let node: ContentsNode
        let depth: Int
        var id: String { node.id }
    }

    /// The tree with each Markdown file's headings under it.
    private var tree: [ContentsNode] {
        func attach(_ node: ContentsNode) -> ContentsNode {
            var node = node
            if node.kind == .chapter, let path = node.path, node.fragment == nil, node.children.isEmpty,
               FolderScanner.isMarkdown(path) {
                let list = path == currentPath ? (liveHeadings ?? headings[path]) : headings[path]
                node.children = Contents.sections(list ?? [], path: path)
            } else {
                node.children = node.children.map(attach)
            }
            return node
        }
        return nodes.map(attach)
    }

    /// The row being read: in a Markdown file, the last heading at or above the reading line;
    /// elsewhere, as `Contents.currentID` decides.
    private func currentID(in tree: [ContentsNode]) -> String? {
        guard let currentPath else { return nil }
        guard let base = Contents.currentID(in: tree, documents: documents, path: currentPath, heading: currentHeading)
        else { return nil }
        guard FolderScanner.isMarkdown(currentPath), let line = currentLine,
              let file = Contents.flatten(tree).first(where: { $0.path == currentPath && $0.kind == .chapter }) else { return base }
        let section = Contents.flatten(file.children).last { ($0.line ?? .max) <= line }
        return section?.id ?? file.id
    }

    var body: some View {
        let tree = tree
        let current = currentID(in: tree)
        let lineage = current.map { Contents.lineage(of: $0, in: tree) } ?? []
        VStack(spacing: 0) {
        searchField
        ScrollViewReader { proxy in
            List {
                if query.isEmpty {
                    if let onInfo {
                        Button(action: onInfo) {
                            Label("Document info", systemImage: "info.circle")
                                .font(.subheadline)
                                .foregroundStyle(Color.primary)
                        }
                        .listRowBackground(Color.clear)
                    }
                    ForEach(rows(tree)) { row in
                        rowView(row, current: current, lineage: lineage)
                            .id(row.id)
                    }
                } else {
                    searchResults(tree)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .onAppear {
                guard !prepared else { return }
                prepared = true
                expanded = defaultExpansion(tree, lineage: lineage)
                if let current {
                    // After the first layout, or the list ignores it.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(60))
                        proxy.scrollTo(current, anchor: .center)
                    }
                }
            }
            .onChange(of: current) { _, _ in
                // Reading on into another chapter opens it here too.
                expanded.formUnion(lineage.dropLast())
            }
        }
        }
    }

    // MARK: Rows

    private func rows(_ nodes: [ContentsNode], depth: Int = 0) -> [Row] {
        nodes.flatMap { node -> [Row] in
            let row = Row(node: node, depth: depth)
            guard !node.children.isEmpty, expanded.contains(node.id) else { return [row] }
            return [row] + rows(node.children, depth: depth + 1)
        }
    }

    /// Parts and books open; the chapter being read open to its sections; and a book's top level
    /// open when every entry there has entries under it (it lists parts, not chapters).
    private func defaultExpansion(_ tree: [ContentsNode], lineage: [String]) -> Set<String> {
        var out = Set(lineage.dropLast())
        if let last = lineage.last { out.insert(last) }
        func walk(_ nodes: [ContentsNode]) {
            let allGroups = !nodes.isEmpty && nodes.allSatisfy { !$0.children.isEmpty }
            for node in nodes {
                switch node.kind {
                case .part, .book:
                    out.insert(node.id)
                    walk(node.children)
                case .chapter:
                    // A Markdown file's sections only open when it is the one being read.
                    if allGroups && !FolderScanner.isMarkdown(node.path ?? "") { out.insert(node.id) }
                case .section:
                    break
                }
            }
        }
        walk(tree)
        return out
    }

    private func toggle(_ id: String) {
        withAnimation(.easeOut(duration: 0.2)) {
            if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
        }
    }

    @ViewBuilder
    private func rowView(_ row: Row, current: String?, lineage: [String]) -> some View {
        let node = row.node
        let isCurrent = node.id == current
        let onPath = lineage.contains(node.id)
        let canExpand = !node.children.isEmpty
        HStack(spacing: 10) {
            Button {
                if node.path == nil { toggle(node.id) } else { onSelect(node) }
            } label: {
                HStack(spacing: 10) {
                    label(node, onPath: onPath, isCurrent: isCurrent)
                    Spacer(minLength: 0)
                    if node.kind == .chapter, let path = node.path, finished.contains(path), !onPath {
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityLabel("Read")
                    }
                }
                .padding(.trailing, canExpand ? 0 : 10) // lines ticks up with the arrows
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isCurrent ? .isSelected : [])

            if canExpand {
                Button { toggle(node.id) } label: {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded.contains(node.id) ? 90 : 0))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded.contains(node.id) ? "Collapse \(node.title)" : "Expand \(node.title)")
            }
        }
        .padding(.leading, CGFloat(row.depth) * 18)
        .padding(.top, node.kind == .part && row.depth == 0 ? 10 : 0)
        .listRowSeparator(node.kind == .section ? .hidden : .automatic)
        .listRowBackground(
            HStack(spacing: 0) {
                if isCurrent {
                    Capsule().fill(Color.accentColor).frame(width: 3).padding(.vertical, 8)
                }
                Spacer(minLength: 0)
            }
            .background(isCurrent ? Color.accentColor.opacity(0.08) : Color.clear)
        )
    }

    @ViewBuilder
    private func label(_ node: ContentsNode, onPath: Bool, isCurrent: Bool) -> some View {
        switch node.kind {
        case .part:
            Text(node.title.uppercased())
                .font(.footnote.weight(.semibold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
        case .book:
            Label(node.title, systemImage: "book.closed")
                .font(.headline)
                .foregroundStyle(.primary)
        case .chapter:
            Text(node.title)
                .font(.body.weight(onPath ? .semibold : .regular))
                .foregroundStyle(.primary)
                .padding(.vertical, 4)
        case .section:
            Text(node.title)
                .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                .foregroundStyle(onPath ? Color.primary : Color.secondary)
        }
    }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search contents", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { if !query.isEmpty { onSearchText(query) } }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(.tertiarySystemFill), in: .capsule)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func searchResults(_ tree: [ContentsNode]) -> some View {
        let matches = matching(tree)
        ForEach(matches, id: \.node.id) { match in
            Button { onSelect(match.node) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(match.node.title).foregroundStyle(.primary)
                    if let parent = match.parent {
                        Text(parent)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
        }
        Button { onSearchText(query) } label: {
            Label("Search the text for “\(query)”", systemImage: "text.magnifyingglass")
                .foregroundStyle(Color.accentColor)
        }
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    /// Entries whose title holds the query, each with the title of the entry it sits in.
    private func matching(_ tree: [ContentsNode]) -> [(node: ContentsNode, parent: String?)] {
        var out: [(ContentsNode, String?)] = []
        func walk(_ nodes: [ContentsNode], parent: String?) {
            for node in nodes {
                if node.path != nil, node.title.localizedStandardContains(query) { out.append((node, parent)) }
                walk(node.children, parent: node.title)
            }
        }
        walk(tree, parent: nil)
        return out
    }
}
