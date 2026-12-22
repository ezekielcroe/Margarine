import SwiftUI

/// The front of a book: its own cover, or one drawn from its name.
struct CoverView: View {
    let source: CoverSource
    /// What to call it until its cover has been read.
    let title: String
    /// The title the book gives itself, once it is known.
    var onTitle: (String) -> Void = { _ in }

    @State private var loaded: CoverFace?

    var body: some View {
        let face = loaded ?? CoverStore.shared.held(source)
        // One view whichever it is, so shelves can lay out a row of them without drawing each.
        ZStack {
            if let image = face?.image {
                Image(uiImage: image).resizable().scaledToFit().coverFinish()
            } else {
                DrawnCover(title: face?.title ?? title, author: face?.author).coverFinish()
            }
        }
        // Below what the finger is doing, so covers being read never hold up a scroll.
        .task(id: source, priority: .utility) {
            guard let face = await CoverStore.shared.face(for: source), !Task.isCancelled else { return }
            if loaded != face { loaded = face }
            if let title = face.title { onTitle(title) }
        }
        .accessibilityHidden(true) // what it stands in says the title
    }
}

private extension View {
    /// The fold, the edge and the shadow every cover has.
    func coverFinish() -> some View {
        overlay { CoverBinding() }
            .clipShape(.rect(cornerRadius: 4))
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
            // The shadow of a plain shape: cheaper than one worked out from the picture.
            .background { RoundedRectangle(cornerRadius: 4).fill(.black).shadow(color: .black.opacity(0.28), radius: 4, x: 1, y: 2) }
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
struct DrawnCover: View {
    @Environment(SettingsStore.self) private var store
    let title: String
    let author: String?

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            VStack(spacing: width * 0.06) {
                Spacer(minLength: 0).frame(maxHeight: width * 0.16)
                Text(title)
                    .font(titleFont(size: width * 0.14))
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
            .padding(width * 0.11)
            .frame(width: width, height: geo.size.height)
            .foregroundStyle(Cloth.ink)
            // A little light from above: SwiftUI's own `.gradient` washes these colours out.
            .background(LinearGradient(colors: [.white.opacity(0.09), .black.opacity(0.1)], startPoint: .top, endPoint: .bottom))
            .background(Cloth.color(for: title))
            .overlay {
                Rectangle().strokeBorder(Cloth.ink.opacity(0.35), lineWidth: max(0.5, width * 0.006)).padding(width * 0.06)
            }
        }
        .aspectRatio(2 / 3, contentMode: .fit)
    }

    private func titleFont(size: CGFloat) -> Font { store.settings.bindingFont(size: size) }
}

extension ReaderSettings {
    /// The reading font, as it is stamped on covers and spines.
    func bindingFont(size: CGFloat) -> SwiftUI.Font {
        if let family = FontLibrary.shared.family(id: userFontID) {
            return .custom(family.previewName, fixedSize: size)
        }
        return font.preview(size: size, weight: .semibold)
    }
}

/// A bookcloth colour, dark enough for cream lettering in light and dark mode alike.
struct Cloth: Equatable {
    var red: Double
    var green: Double
    var blue: Double

    static let ink = Color(red: 0.97, green: 0.93, blue: 0.84)
    static let `default` = all[0]

    private static let all = [
        Cloth(red: 0.48, green: 0.23, blue: 0.18), // rust
        Cloth(red: 0.23, green: 0.35, blue: 0.44), // slate
        Cloth(red: 0.28, green: 0.35, blue: 0.25), // moss
        Cloth(red: 0.40, green: 0.27, blue: 0.35), // plum
        Cloth(red: 0.47, green: 0.34, blue: 0.13), // ochre
        Cloth(red: 0.18, green: 0.32, blue: 0.31), // teal
        Cloth(red: 0.38, green: 0.29, blue: 0.22), // umber
        Cloth(red: 0.25, green: 0.26, blue: 0.41), // indigo
    ]

    var color: Color { Color(red: red, green: green, blue: blue) }

    /// The colour that always goes with a name.
    static func color(for name: String) -> Color { all[index(for: name)].color }

    /// A colour for each folder: its name's own, or the next one free, so that no two shelves look
    /// alike until there are more shelves than colours.
    static func assigned(to folders: [(id: UUID, name: String)]) -> [UUID: Cloth] {
        var result: [UUID: Cloth] = [:]
        var free = Set(all.indices)
        for folder in folders {
            if free.isEmpty { free = Set(all.indices) }
            var index = index(for: folder.name)
            while !free.contains(index) { index = (index + 1) % all.count }
            free.remove(index)
            result[folder.id] = all[index]
        }
        return result
    }

    private static func index(for name: String) -> Int { Int(StableHash.of(name) % UInt64(all.count)) }

    /// A little lighter or darker and warmer or cooler for each document, so spines side by side stay apart.
    func shade(for document: String) -> Color {
        let hash = StableHash.of(document)
        let light = 1 + (Double((hash >> 8) % 5) - 2) * 0.075
        let warm = (Double((hash >> 16) % 5) - 2) * 0.035
        return Color(red: red * light * (1 + warm), green: green * light, blue: blue * light * (1 - warm))
    }
}
