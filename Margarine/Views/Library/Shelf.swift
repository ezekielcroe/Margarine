import SwiftUI

/// Where on the Library a cover sits. The same folder can be on the card and on the shelf at once,
/// so each has its own identity for the zoom into the reader.
enum CoverPlace: String {
    case card, shelf

    func id(for folder: LibraryFolder) -> String { "\(rawValue)-\(folder.id.uuidString)" }
}

/// The folder being read, a tap away at the top of the Library.
struct ContinueCard: View {
    let folder: LibraryFolder
    let zoom: Namespace.ID
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 18) {
                CoverView(folder: folder)
                    .matchedTransitionSource(id: CoverPlace.card.id(for: folder), in: zoom)
                    .frame(width: 84, height: 126)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Continue reading")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(folder.displayTitle)
                        .font(.system(.title3, design: .serif, weight: .semibold))
                        .lineLimit(2)
                    if let place = folder.shelfPlace {
                        Text(place).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let progress = folder.progress {
                        ReadingBar(progress: progress).padding(.top, 6)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(16)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 22))
            .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

private struct ReadingBar: View {
    let progress: Double

    var body: some View {
        HStack(spacing: 10) {
            ProgressView(value: min(max(progress, 0), 1)).frame(maxWidth: 220)
            Text(progress, format: .percent.precision(.fractionLength(0)))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

struct ShelfGrid: View {
    let folders: [LibraryFolder]
    let zoom: Namespace.ID
    let onOpen: (LibraryFolder) -> Void
    let onRemove: (LibraryFolder) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 190), spacing: 24, alignment: .top)],
                  alignment: .leading, spacing: 28) {
            ForEach(folders) { folder in
                ShelfItem(folder: folder, zoom: zoom, onOpen: { onOpen(folder) }, onRemove: { onRemove(folder) })
            }
        }
    }
}

private struct ShelfItem: View {
    let folder: LibraryFolder
    let zoom: Namespace.ID
    let onOpen: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onOpen) {
                // Covers of any shape stand on the same line.
                Color.clear
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .overlay(alignment: .bottom) {
                        CoverView(folder: folder)
                            .matchedTransitionSource(id: CoverPlace.shelf.id(for: folder), in: zoom)
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .contextMenu { RemoveButton(action: onRemove) }
            .accessibilityLabel(folder.displayTitle)
            .accessibilityValue(folder.shelfStatus)
            HStack(alignment: .top, spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.displayTitle).font(.subheadline.weight(.medium)).lineLimit(2)
                    Text(folder.shelfStatus).font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityHidden(true)
                Spacer(minLength: 0)
                Menu {
                    RemoveButton(action: onRemove)
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .menuStyle(.button)
                .buttonStyle(.plain) // grey dots, without greying the menu's own icons
                .padding(.top, -12)
                .padding(.trailing, -12)
                .accessibilityLabel("More for \(folder.displayTitle)")
            }
        }
    }
}

private struct RemoveButton: View {
    let action: () -> Void

    var body: some View {
        Button("Remove…", systemImage: "minus.circle", role: .destructive, action: action)
    }
}

private extension LibraryFolder {
    /// The document it was left at, by the title the reader showed.
    var shelfPlace: String? {
        lastDocumentPath.map { lastDocumentTitle ?? Contents.displayName(FolderScanner.title(forFileName: ($0 as NSString).lastPathComponent)) }
    }

    var shelfStatus: String {
        guard lastDocumentPath != nil else { return isSample ? "A short tour" : "Not started" }
        guard let progress else { return "Started" }
        if isFinished { return "Finished" }
        return progress < 0.01 ? "Just started" : "\(progress.formatted(.percent.precision(.fractionLength(0)))) read"
    }
}
