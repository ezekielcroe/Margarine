import SwiftUI

/// The bar under the page while the controls show: the place, how far through, and a slider along
/// the whole book or folder. Dragging it names the chapter under the thumb; letting go opens it.
struct ReaderBar: View {
    /// "The Harbour · ¶12".
    let address: String
    /// "34% of book · 6 min left in chapter".
    let detail: String
    /// "of book", "of folder", or empty for a document on its own.
    let whole: String
    /// How far through the whole, 0...1.
    let position: Double
    let enabled: Bool
    let hasPrevious: Bool
    let hasNext: Bool
    /// "Back to The Harbour · ¶12", when there is somewhere to go back to.
    let backLabel: String?
    /// The title of the document at a point along the whole.
    let titleAt: (Double) -> String
    let onScrub: (Double) -> Void
    let onStep: (_ next: Bool) -> Void
    let onBack: () -> Void
    let onCopyCitation: () -> Void
    let onCopyLink: () -> Void

    /// Where the thumb is while it is held, and until the page has caught up with it.
    @State private var held: Double?
    @State private var isDragging = false

    private var shownAddress: String { held.map(titleAt) ?? address }
    private var shownDetail: String {
        held.map { "\(Int(($0 * 100).rounded()))% \(whole)".trimmingCharacters(in: .whitespaces) } ?? detail
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button { onStep(false) } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }
                .disabled(!hasPrevious)
                .keyboardShortcut("[", modifiers: .command)
                .accessibilityLabel("Previous document")

                if let backLabel {
                    Button(action: onBack) {
                        Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(backLabel)
                    .help(backLabel)
                }

                place

                Button { onStep(true) } label: {
                    Image(systemName: "chevron.right").frame(width: 44, height: 44)
                }
                .disabled(!hasNext)
                .keyboardShortcut("]", modifiers: .command)
                .accessibilityLabel("Next document")
            }
            slider
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
        .tint(.primary)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        // A tick for each chapter the thumb passes.
        .sensoryFeedback(.selection, trigger: held.map(titleAt)) { old, new in old != nil && new != nil }
        .onChange(of: position) { _, _ in if !isDragging { held = nil } }
    }

    /// Tap to copy a citation; hold for a link too.
    private var place: some View {
        Button(action: onCopyCitation) {
            VStack(spacing: 1) {
                Text(shownAddress)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .truncationMode(.middle)
                Text(shownDetail)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .contextMenu {
            Button("Copy Citation", systemImage: "quote.opening", action: onCopyCitation)
            Button("Copy Link", systemImage: "link", action: onCopyLink)
        }
        .accessibilityLabel("\(shownAddress), \(shownDetail)")
        .accessibilityHint("Copies a citation for this place")
    }

    private var slider: some View {
        Slider(value: Binding(get: { held ?? position }, set: { held = $0 }), in: 0...1) {
            Text("Place in the \(whole.isEmpty ? "document" : whole.replacingOccurrences(of: "of ", with: ""))")
        } onEditingChanged: { editing in
            isDragging = editing
            guard !editing, let target = held else { return }
            onScrub(target)
            // The page may land where it already was, which reports no new position.
            Task {
                try? await Task.sleep(for: .seconds(1))
                if !isDragging { held = nil }
            }
        }
        .controlSize(.mini)
        .disabled(!enabled)
        .accessibilityValue("\(shownAddress), \(shownDetail)")
    }
}
