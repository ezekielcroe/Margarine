import SwiftUI

/// Where something stands in the Library: the shelf, and the item on it. A reader opens out of its
/// place and closes back into it.
struct ShelfPlace: Hashable {
    let folderID: UUID
    /// The item's ID on its folder's shelf; nil for a book added on its own.
    let item: String?
}

/// Sizes shared by everything on a shelf, before scaling for the reader's text size.
private enum ShelfSize {
    static let cover = CGSize(width: 88, height: 132)
    /// Room for the tallest spine, standing forward, with its ribbon.
    static let row = SpineSize.tallest + 22
    /// How far books stand into the top of the board.
    static let sink: CGFloat = 4
}

/// One folder: its documents as spines and its books cover outwards, on a board with its name.
struct FolderShelf: View {
    let folder: LibraryFolder
    let cloth: Cloth
    /// This is where the reader left off.
    let isCurrent: Bool
    let zoom: Namespace.ID
    /// Opens the item, or the folder where it was left.
    let onOpen: (String?) -> Void
    let onRemove: () -> Void

    var body: some View {
        let list = ShelfStore.shared.lists[folder.id]
        let place = folder.lastDocumentPath.flatMap { list?.item(holding: $0)?.id }
        ShelfBoard(title: folder.displayTitle, status: status(list), onOpen: { onOpen(nil) }) {
            RemoveButton(title: "Remove…", action: onRemove)
        } row: { scale in
            FolderRow(items: list?.items ?? [], left: list?.left ?? 0, cloth: cloth, source: folder.cover(),
                      place: place, isCurrent: isCurrent, scale: scale, zoom: zoom, onOpen: onOpen)
                .overlay(alignment: .bottomLeading) {
                    if let note = note(list) {
                        Text(note)
                            .font(.footnote)
                            .foregroundStyle(ShelfColor.quietInk)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 22)
                    }
                }
        }
        .task(id: folder.id) { await ShelfStore.shared.load(folder) }
    }

    private func status(_ list: ShelfList?) -> String {
        if folder.lastDocumentPath != nil, let progress = folder.progress {
            if folder.isFinished { return "Finished" }
            if progress >= 0.01 { return "\(progress.formatted(.percent.precision(.fractionLength(0)))) read" }
        }
        return list?.summary ?? ""
    }

    private func note(_ list: ShelfList?) -> String? {
        if let list { return list.items.isEmpty ? "No Markdown files or books in here yet" : nil }
        return ShelfStore.shared.unreachable.contains(folder.id) ? "Margarine can’t reach this folder" : nil
    }
}

/// What stands on a folder's shelf, scrolled sideways when it is longer than the board.
private struct FolderRow: View {
    let items: [ShelfItem]
    let left: Int
    let cloth: Cloth
    let source: CoverSource
    /// The item last read.
    let place: String?
    let isCurrent: Bool
    let scale: CGFloat
    let zoom: Namespace.ID
    let onOpen: (String?) -> Void

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView(.horizontal) {
                // Lazy: a folder can hold thousands, and only those on screen are drawn.
                LazyHStack(alignment: .bottom, spacing: 1.5) {
                    ForEach(items.enumerated(), id: \.element.id) { index, item in
                        FolderShelfItem(item: item, index: index, cloth: cloth, source: source, isCurrent: isCurrent && item.id == place,
                                        scale: scale, zoom: zoom, onOpen: onOpen)
                    }
                    if left > 0 { MoreTile(left: left, scale: scale) { onOpen(nil) } }
                }
                .padding(.horizontal, 14)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            // The shelf shows where the reader is in it, also when they come back from another document.
            .onAppear { show(place, in: scroller) }
            .onChange(of: place) { _, place in show(place, in: scroller) }
            .onChange(of: items.isEmpty) { _, _ in show(place, in: scroller) }
        }
    }

    private func show(_ place: String?, in scroller: ScrollViewProxy) {
        guard let place else { return }
        scroller.scrollTo(place, anchor: .center)
    }
}

/// One item of a folder's shelf. A single view whatever its kind, which keeps long rows cheap.
private struct FolderShelfItem: View {
    let item: ShelfItem
    /// Its place along the shelf.
    let index: Int
    let cloth: Cloth
    let source: CoverSource
    let isCurrent: Bool
    let scale: CGFloat
    let zoom: Namespace.ID
    let onOpen: (String?) -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            switch item.kind {
            case .divider:
                DividerCard(title: item.title, scale: scale)
                    .padding(.leading, 6)
            case .document:
                Button { onOpen(item.id) } label: {
                    SpineView(title: item.title, length: item.length, cloth: cloth, isCurrent: isCurrent, scale: scale)
                        .matchedTransitionSource(id: ShelfPlace(folderID: source.folderID, item: item.id), in: zoom)
                }
                .buttonStyle(PulledOut())
                .padding(.horizontal, isCurrent ? 5 : 0)
            case .book:
                Button { onOpen(item.id) } label: {
                    StandingCover(source: bookSource, title: item.title, isCurrent: isCurrent, scale: scale)
                        .matchedTransitionSource(id: ShelfPlace(folderID: source.folderID, item: item.id), in: zoom)
                }
                .buttonStyle(PulledOut())
                .padding(.horizontal, 5)
            }
        }
        .padding(.leading, item.isApart ? 10 : 0)
        .padding(.bottom, isCurrent ? 0 : 3)
        .zIndex(isCurrent ? 1 : 0)
        .animation(.snappy(duration: 0.3), value: isCurrent)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.title)
        .accessibilityValue(isCurrent ? "Reading now" : "")
        .accessibilityHint(item.kind == .book ? "Book" : "")
        .accessibilityAddTraits(item.kind == .divider ? .isHeader : [])
        // VoiceOver goes by the tops of things, and would read a row of different heights out of order.
        .accessibilitySortPriority(-Double(index))
    }

    private var bookSource: CoverSource {
        var source = source
        source.path = item.id
        return source
    }
}

/// The books added on their own, side by side.
struct BookShelf: View {
    let books: [LibraryFolder]
    /// The book the reader left off in.
    let currentID: UUID?
    let zoom: Namespace.ID
    let onOpen: (LibraryFolder) -> Void
    let onRemove: (LibraryFolder) -> Void

    var body: some View {
        ShelfBoard(title: "Books", status: books.count == 1 ? "1 book" : "\(books.count) books", onOpen: nil) {
            ForEach(books) { book in
                RemoveButton(title: "Remove “\(book.displayTitle)”…") { onRemove(book) }
            }
        } row: { scale in
            ScrollViewReader { scroller in
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .bottom, spacing: 11) {
                        ForEach(books) { book in
                            BookShelfItem(book: book, isCurrent: book.id == currentID, scale: scale, zoom: zoom,
                                          onOpen: { onOpen(book) }, onRemove: { onRemove(book) })
                        }
                    }
                    .padding(.horizontal, 19)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onAppear { if let currentID { scroller.scrollTo(currentID, anchor: .center) } }
                .onChange(of: currentID) { _, id in if let id { scroller.scrollTo(id, anchor: .center) } }
            }
        }
    }
}

private struct BookShelfItem: View {
    let book: LibraryFolder
    let isCurrent: Bool
    let scale: CGFloat
    let zoom: Namespace.ID
    let onOpen: () -> Void
    let onRemove: () -> Void

    var body: some View {
        Button(action: onOpen) {
            StandingCover(source: book.cover(), title: book.displayTitle, isCurrent: isCurrent, scale: scale) { title in
                if book.bookTitle != title { book.bookTitle = title }
            }
            .matchedTransitionSource(id: ShelfPlace(folderID: book.id, item: nil), in: zoom)
        }
        .buttonStyle(PulledOut())
        .padding(.bottom, isCurrent ? 0 : 3)
        .contextMenu { RemoveButton(title: "Remove…", action: onRemove) }
        .accessibilityLabel(book.displayTitle)
        .accessibilityValue(status)
    }

    private var status: String {
        guard book.lastDocumentPath != nil, let progress = book.progress else { return "" }
        if book.isFinished { return "Finished" }
        return "\(isCurrent ? "Reading now, " : "")\(progress.formatted(.percent.precision(.fractionLength(0)))) read"
    }
}

/// A book standing cover outwards. Covers of any shape stand on the same line.
private struct StandingCover: View {
    let source: CoverSource
    let title: String
    let isCurrent: Bool
    let scale: CGFloat
    var onTitle: (String) -> Void = { _ in }

    var body: some View {
        Color.clear
            .frame(width: ShelfSize.cover.width * scale, height: ShelfSize.cover.height * scale)
            .overlay(alignment: .bottom) {
                CoverView(source: source, title: title, onTitle: onTitle)
                    .overlay(alignment: .top) { if isCurrent { Ribbon(scale: scale) } }
            }
            .contentShape(.rect)
    }
}

/// What a very large folder has beyond the end of its shelf.
private struct MoreTile: View {
    let left: Int
    let scale: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("and \(left.formatted())\nmore")
                .font(.system(size: 11.5 * scale, weight: .medium))
                .multilineTextAlignment(.center)
                .foregroundStyle(ShelfColor.quietInk)
                .frame(width: 62 * scale, height: 118 * scale)
                .overlay {
                    UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3)
                        .stroke(ShelfColor.quietInk.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.leading, 8)
        .padding(.bottom, 3)
        .accessibilityHint("Opens the folder")
    }
}

/// A row and the board under it: the name opens the folder, and the dots hold the rest.
private struct ShelfBoard<Row: View, Actions: View>: View {
    let title: String
    let status: String
    let onOpen: (() -> Void)?
    @ViewBuilder let actions: Actions
    @ViewBuilder let row: (CGFloat) -> Row

    /// Shelves grow with the text size, up to where a spine still leaves room for its neighbours.
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1

    var body: some View {
        let scale = min(max(textScale, 0.9), 1.5)
        VStack(spacing: -ShelfSize.sink) {
            row(scale)
                .frame(height: ShelfSize.row * scale)
                .frame(maxWidth: .infinity, alignment: .leading)
                .zIndex(1)
            Ledge {
                HStack(spacing: 0) {
                    if let onOpen {
                        Button(action: onOpen) { name }
                            .buttonStyle(.plain)
                            .accessibilityHint("Opens where you left off")
                    } else {
                        name.accessibilityAddTraits(.isHeader)
                    }
                    Menu { actions } label: {
                        Image(systemName: "ellipsis")
                            .foregroundStyle(ShelfColor.quietInk)
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain) // quiet dots, without greying the menu's own icons
                    .padding(.vertical, -7) // easier to hit than the board is tall
                    .accessibilityLabel("More for \(title)")
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// "7 documents" of "7 documents, 1 book".
    private var shortStatus: String { status.components(separatedBy: ", ").first ?? status }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.system(.subheadline, design: .serif, weight: .semibold))
                .foregroundStyle(ShelfColor.ink)
                .layoutPriority(1)
            Spacer(minLength: 0)
            // The name comes first: on a narrow screen the status gives way.
            ViewThatFits(in: .horizontal) {
                Text(status)
                Text(shortStatus)
                Color.clear.frame(width: 0, height: 0)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(ShelfColor.quietInk)
        }
        .lineLimit(1)
        .padding(.leading, 14)
        .padding(.vertical, 6)
        .contentShape(.rect)
        // In full, also when there was no room to show it.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(status)
    }
}

/// A book being taken off the shelf: it lifts a little under the finger.
private struct PulledOut: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .offset(y: configuration.isPressed && !reduceMotion ? -7 : 0)
            .opacity(configuration.isPressed && reduceMotion ? 0.7 : 1)
            .animation(.spring(duration: 0.22, bounce: 0.2), value: configuration.isPressed)
    }
}

private struct RemoveButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(title, systemImage: "minus.circle", role: .destructive, action: action)
    }
}
