import SwiftUI

// MARK: - Files in the folder

struct NavigatorList: View {
    let nodes: [DocNode]
    let documents: [String]
    let currentPath: String?
    let states: [String: DocumentState]
    /// Front-matter titles to show under file names (only when the reader turned that on).
    var subtitles: [String: String] = [:]
    /// Titles that aren't file names: books' chapters.
    var titles: [String: String] = [:]
    /// In the side panel there is no navigation bar of its own: `.searchable` would put the field in
    /// the reader's bar, across the page. The panel gets a field above the list instead.
    var inlineSearch = false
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
                let matches = documents.filter {
                    $0.localizedStandardContains(query) || (subtitles[$0]?.localizedStandardContains(query) ?? false)
                        || (titles[$0]?.localizedStandardContains(query) ?? false)
                }
                if matches.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    ForEach(matches, id: \.self) { path in
                        Button { onSelect(path) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(titles[path] ?? FolderScanner.title(forFileName: (path as NSString).lastPathComponent))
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
        .modifier(FileSearch(query: $query, inline: inlineSearch))
    }
}

private struct FileSearch: ViewModifier {
    @Binding var query: String
    let inline: Bool

    func body(content: Content) -> some View {
        if inline {
            content.safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Find a file", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Clear")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(.tertiarySystemFill), in: .capsule)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
        } else {
            content.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a file")
        }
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
                Label(node.title, systemImage: FolderScanner.isBook(node.name) ? "book.closed" : "folder")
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
