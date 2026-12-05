import SwiftUI

/// The second page of split view: the same folder open at another place, side by side with the main
/// reader on a wide screen (the Duo's inner screen), to read one part while looking at another.
@Observable
final class SecondReader {
    let controller = ReaderController()
    var path: String?
    /// Counts reads started for this page: a read that finishes after a later one started is dropped.
    var opens = 0
}

struct SplitReaderPane: View {
    let second: SecondReader
    let title: String
    let background: Color
    let scrollEnabled: Bool
    let headings: [RenderInfo.Heading]
    let marks: [Annotation]
    /// The main reader's controls (and the status bar) are hidden.
    var barHidden = true
    let onGoToLine: (Int) -> Void
    let onGoToAnnotation: (Annotation) -> Void
    let onSwap: () -> Void
    let onClose: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            ReaderWebView(controller: second.controller, background: UIColor(background),
                          scrollEnabled: scrollEnabled, immersive: true, barHidden: barHidden, annotates: false)
                .ignoresSafeArea()
            bar
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Second page")
    }

    private var bar: some View {
        HStack(spacing: 2) {
            Menu {
                if !headings.isEmpty {
                    Section("Contents") {
                        ForEach(headings, id: \.self) { heading in
                            Button(String(repeating: "   ", count: max(0, heading.level - minLevel)) + heading.text) {
                                onGoToLine(heading.line)
                            }
                        }
                    }
                }
                if !marks.isEmpty {
                    Section("Bookmarks") {
                        ForEach(marks) { mark in
                            Button(AnnotationsList.excerpt(mark), systemImage: "bookmark") {
                                onGoToAnnotation(mark)
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "list.bullet").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Go to, in the second page")

            VStack(spacing: 1) {
                let place = second.controller.address?.label.nilIfEmpty ?? title
                Text(place)
                    .font(.footnote.weight(.medium))
                    .truncationMode(.middle)
                if place != title {
                    Text(title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)

            Button(action: onSwap) {
                Image(systemName: "arrow.left.arrow.right").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Swap the two pages")
            .help("Swap the two pages")
            Button(action: onClose) {
                Image(systemName: "xmark").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Close the second page")
            .help("Close the second page")
        }
        .padding(.horizontal, 4)
        .glassEffect(.regular, in: .capsule)
    }

    private var minLevel: Int { headings.map(\.level).min() ?? 1 }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
