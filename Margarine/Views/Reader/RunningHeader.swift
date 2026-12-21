import SwiftUI

/// The line at the top of a page in page mode, as in a printed book: the chapter, or on a two-page
/// spread the book on the left and the chapter on the right.
struct RunningHeader: View {
    let book: String
    let chapter: String
    let columns: Int
    let color: Color

    @Environment(SettingsStore.self) private var store

    var body: some View {
        GeometryReader { geo in
            // Centred on the page, which runs under a side inset (the Duo cover's camera), but never
            // wide enough to reach into it.
            let side = max(28, geo.safeAreaInsets.leading, geo.safeAreaInsets.trailing)
            HStack(spacing: 0) {
                if columns > 1 { line(book, side: side) }
                line(chapter, side: side)
            }
            .frame(width: geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing)
            .offset(x: -geo.safeAreaInsets.leading)
        }
        .padding(.top, 12)
        .frame(maxHeight: 34)
        .foregroundStyle(color)
        .allowsHitTesting(false)
        .accessibilityHidden(true) // the title bar says it
    }

    private func line(_ text: String, side: CGFloat) -> some View {
        Text(text)
            .font(store.settings.previewFont(size: 12).smallCaps())
            .tracking(0.6)
            .lineLimit(1)
            .padding(.horizontal, side + 8)
            .frame(maxWidth: .infinity)
    }
}
