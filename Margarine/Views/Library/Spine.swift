import SwiftUI

/// A Markdown file on the shelf: a cloth spine with its title running down it.
struct SpineView: View {
    @Environment(SettingsStore.self) private var store
    let title: String
    let length: Int
    /// The colour all the folder's spines share.
    let cloth: Cloth
    /// The document being read: it stands forward, with a ribbon.
    let isCurrent: Bool
    let scale: CGFloat

    var body: some View {
        let size = SpineSize(title: title, length: length)
        let width = size.width * scale
        let height = (isCurrent ? SpineSize.tallest + 6 : size.height) * scale
        Text(title)
            .font(store.settings.bindingFont(size: 12.5 * scale))
            .lineLimit(size.lines)
            .lineSpacing(-1)
            .minimumScaleFactor(0.85)
            .foregroundStyle(Cloth.ink)
            // Laid out along the spine, then turned to read from the top down.
            .frame(width: height - 26 * scale, height: width - 4, alignment: .leading)
            .rotationEffect(.degrees(90))
            .frame(width: width, height: height)
            .background { SpineCloth(color: cloth.shade(for: title), scale: scale, isRaised: isCurrent) }
            .overlay(alignment: .top) { if isCurrent { Ribbon(scale: scale) } }
            .environment(\.layoutDirection, .leftToRight)
    }
}

/// The cloth: rounded towards its edges by light and shade, with a rule near the top and the foot.
private struct SpineCloth: View {
    let color: Color
    let scale: CGFloat
    let isRaised: Bool

    private static let rounding = LinearGradient(stops: [
        .init(color: .white.opacity(0.22), location: 0),
        .init(color: .white.opacity(0.07), location: 0.14),
        .init(color: .clear, location: 0.5),
        .init(color: .black.opacity(0.24), location: 1),
    ], startPoint: .leading, endPoint: .trailing)

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 2.5, bottomLeadingRadius: 1, bottomTrailingRadius: 1, topTrailingRadius: 2.5)
        shape.fill(color)
            .shadow(color: .black.opacity(isRaised ? 0.38 : 0), radius: isRaised ? 6 : 0, y: isRaised ? 2 : 0)
            .overlay { shape.fill(Self.rounding) }
            .overlay {
                VStack {
                    Rectangle().frame(height: 1)
                    Spacer(minLength: 0)
                    Rectangle().frame(height: 1)
                }
                .foregroundStyle(Cloth.ink.opacity(0.42))
                .padding(.vertical, 8 * scale)
            }
    }
}

/// The ribbon marking the place, showing above the pages.
struct Ribbon: View {
    let scale: CGFloat

    var body: some View {
        RibbonShape()
            .fill(Color(red: 0.78, green: 0.25, blue: 0.18))
            .frame(width: 9 * scale, height: 13 * scale)
            .offset(y: -12 * scale)
            .accessibilityHidden(true)
    }
}

private struct RibbonShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.28))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

/// A card between spines, naming the subfolder that follows.
struct DividerCard: View {
    let title: String
    let scale: CGFloat

    var body: some View {
        let height = 114 * scale
        Text(title.uppercased())
            .font(.system(size: 9.5 * scale, weight: .semibold))
            .tracking(0.7)
            .lineLimit(1)
            .foregroundStyle(ShelfColor.cardInk)
            .frame(width: height - 14 * scale, height: 17 * scale)
            .rotationEffect(.degrees(90))
            .frame(width: 17 * scale, height: height)
            .background {
                let shape = UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3)
                shape.fill(ShelfColor.card).overlay { shape.stroke(ShelfColor.cardInk.opacity(0.3), lineWidth: 0.5) }
            }
            .environment(\.layoutDirection, .leftToRight)
    }
}
