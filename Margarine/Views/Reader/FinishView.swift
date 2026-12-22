import SwiftUI

/// What the closing screen says about a book or folder that has been read to its end.
struct Finish: Identifiable {
    let id = UUID()
    var title: String
    var author: String?
    var isBook: Bool
    /// The Library entry itself, rather than a book inside a folder.
    var isWhole: Bool
    var seconds: TimeInterval
    var highlights: Int
    var notes: Int
    /// What follows, when a book ends and its folder goes on.
    var next: (path: String, title: String)?
    /// Where it begins, to read it again.
    var first: String?

    /// "1h 20m"; nil for less than a minute.
    var time: String? {
        guard seconds >= 60 else { return nil }
        return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
    }

    var hasStats: Bool { time != nil || highlights > 0 || notes > 0 }
}

/// The screen after the last page: the cover, the time it took and the marks made, and where to go.
struct FinishView: View {
    let finish: Finish
    let folder: LibraryFolder
    let background: Color
    let onNext: (String) -> Void
    let onRestart: (String) -> Void
    let onExport: (ExportFormat) -> Void
    let onLibrary: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(SettingsStore.self) private var store
    @State private var hasAppeared = false

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 28) {
                        cover
                            .frame(maxHeight: min(280, max(140, geo.size.height * 0.36)))
                        heading
                        if finish.hasStats { FinishStats(finish: finish) }
                        actions.frame(maxWidth: 320)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .background(background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back to the Page", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .sensoryFeedback(.success, trigger: hasAppeared)
        .onAppear { hasAppeared = true }
    }

    @ViewBuilder
    private var cover: some View {
        if finish.isWhole {
            CoverView(source: folder.cover(), title: folder.displayTitle)
        } else {
            DrawnCover(title: finish.title, author: finish.author)
                .clipShape(.rect(cornerRadius: 5))
                .shadow(color: .black.opacity(0.22), radius: 7, y: 4)
                .accessibilityHidden(true)
        }
    }

    private var heading: some View {
        VStack(spacing: 6) {
            Text(finish.isBook ? "You’ve finished" : "You’ve reached the end of")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(finish.title)
                .font(store.settings.previewFont(size: 26, weight: .semibold))
                .multilineTextAlignment(.center)
            if let author = finish.author {
                Text(author).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var actions: some View {
        VStack(spacing: 12) {
            if let next = finish.next {
                Button { onNext(next.path) } label: {
                    Text("Read “\(next.title)”").lineLimit(1).frame(maxWidth: .infinity)
                        .foregroundStyle(background)
                }
                .buttonStyle(.borderedProminent)
                libraryButton.buttonStyle(.bordered)
            } else {
                // The label takes the page's own colour: the button is ink on it, light or dark.
                libraryButton.foregroundStyle(background).buttonStyle(.borderedProminent)
            }
            if finish.isWhole, finish.highlights + finish.notes > 0 {
                Menu {
                    Button("Markdown", systemImage: "doc.richtext") { onExport(.markdown) }
                    Button("JSON", systemImage: "curlybraces") { onExport(.json) }
                    Button("Web Annotation", systemImage: "globe") { onExport(.webAnnotation) }
                } label: {
                    Text("Export Highlights").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            if let first = finish.first {
                Button("Read Again") { onRestart(first) }
                    .frame(minHeight: 44)
            }
        }
        .controlSize(.large)
        .tint(.primary)
    }

    private var libraryButton: some View {
        Button(action: onLibrary) {
            Text("Return to Library")
                .frame(maxWidth: .infinity)
        }
    }
}

/// Time, highlights and notes, side by side. What there is none of is left out.
private struct FinishStats: View {
    let finish: Finish

    var body: some View {
        HStack(alignment: .top, spacing: 32) {
            if let time = finish.time { stat(time, "reading") }
            if finish.highlights > 0 { stat("\(finish.highlights)", finish.highlights == 1 ? "highlight" : "highlights") }
            if finish.notes > 0 { stat("\(finish.notes)", finish.notes == 1 ? "note" : "notes") }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.weight(.semibold).monospacedDigit())
            Text(label).font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
