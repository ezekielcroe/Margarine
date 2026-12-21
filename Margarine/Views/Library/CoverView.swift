import SwiftUI

/// The front of a Library entry: the book's own cover, or one drawn from its name.
struct CoverView: View {
    let folder: LibraryFolder

    var body: some View {
        let face = CoverStore.shared.faces[folder.id]
        Group {
            if let image = face?.image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                DrawnCover(title: folder.displayTitle, author: face?.author)
            }
        }
        .overlay { CoverBinding() }
        .clipShape(.rect(cornerRadius: 5))
        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
        .compositingGroup()
        .shadow(color: .black.opacity(0.22), radius: 7, y: 4)
        .task(id: folder.id) { await CoverStore.shared.load(folder) }
        .accessibilityHidden(true) // the title beside every cover says the same
    }
}

/// The fold where a cover meets the spine: a dark line with light either side.
private struct CoverBinding: View {
    var body: some View {
        LinearGradient(stops: [
            .init(color: .white.opacity(0.16), location: 0),
            .init(color: .black.opacity(0.16), location: 0.028),
            .init(color: .white.opacity(0.12), location: 0.045),
            .init(color: .clear, location: 0.09),
        ], startPoint: .leading, endPoint: .trailing)
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// A cloth-bound cover: the title in the reading font, on a colour that always goes with the name.
private struct DrawnCover: View {
    @Environment(SettingsStore.self) private var store
    let title: String
    let author: String?

    private static let ink = Color(red: 0.97, green: 0.93, blue: 0.84)

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            VStack(spacing: width * 0.06) {
                Spacer(minLength: 0).frame(maxHeight: width * 0.16)
                Text(title)
                    .font(titleFont(size: width * 0.125))
                    .multilineTextAlignment(.center)
                    .lineLimit(5)
                    .minimumScaleFactor(0.6)
                Rectangle().frame(width: width * 0.16, height: max(0.5, width * 0.006)).opacity(0.7)
                Spacer(minLength: 0)
                if let author {
                    Text(author)
                        .font(titleFont(size: width * 0.075))
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .multilineTextAlignment(.center)
                        .opacity(0.85)
                }
            }
            .padding(width * 0.12)
            .frame(width: width, height: geo.size.height)
            .foregroundStyle(Self.ink)
            // A little light from above: SwiftUI's own `.gradient` washes these colours out.
            .background(LinearGradient(colors: [.white.opacity(0.09), .black.opacity(0.1)], startPoint: .top, endPoint: .bottom))
            .background(Cloth.color(for: title))
            .overlay {
                Rectangle().strokeBorder(Self.ink.opacity(0.35), lineWidth: max(0.5, width * 0.006)).padding(width * 0.06)
            }
        }
        .aspectRatio(2 / 3, contentMode: .fit)
    }

    private func titleFont(size: CGFloat) -> Font {
        if let family = FontLibrary.shared.family(id: store.settings.userFontID) {
            return .custom(family.previewName, fixedSize: size)
        }
        return store.settings.font.preview(size: size, weight: .semibold)
    }
}

/// Bookcloth colours, dark enough for cream lettering in light and dark mode alike.
private enum Cloth {
    private static let colors: [Color] = [
        Color(red: 0.48, green: 0.23, blue: 0.18), // rust
        Color(red: 0.18, green: 0.28, blue: 0.35), // slate
        Color(red: 0.28, green: 0.35, blue: 0.25), // moss
        Color(red: 0.40, green: 0.27, blue: 0.35), // plum
        Color(red: 0.47, green: 0.34, blue: 0.13), // ochre
        Color(red: 0.18, green: 0.32, blue: 0.31), // teal
        Color(red: 0.34, green: 0.26, blue: 0.20), // umber
        Color(red: 0.25, green: 0.26, blue: 0.41), // indigo
    ]

    /// FNV-1a: Swift's own hash changes on every launch, and a book must keep its colour.
    static func color(for name: String) -> Color {
        let hash = name.utf8.reduce(UInt64(0xCBF2_9CE4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
        return colors[Int(hash % UInt64(colors.count))]
    }
}
