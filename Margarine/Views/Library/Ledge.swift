import SwiftUI

/// The bookcase, in plain paper tones that sit well with the reading page.
enum ShelfColor {
    static let wallTop = adaptive(0xF8F3EA, 0x1A1714)
    static let wallFoot = adaptive(0xF3ECDF, 0x141210)
    static let top = adaptive(0xEFE5D2, 0x40382E)
    static let front = adaptive(0xE2D6BF, 0x2F2922)
    static let edge = adaptive(0xCBBB9E, 0x191511)
    static let ink = adaptive(0x3B3024, 0xECE3D3)
    static let quietInk = adaptive(0x6A5B47, 0xA99D8A)
    static let card = adaptive(0xFBF6EA, 0xCFC4AE)
    static let cardInk = adaptive(0x6D5C45, 0x574935)

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { UIColor(hex: $0.userInterfaceStyle == .dark ? dark : light) })
    }
}

private extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// The board a row of books stands on: its top, seen a little from above, and the front edge that
/// carries the label.
struct Ledge<Label: View>: View {
    @ViewBuilder var label: Label

    /// How deep the top looks. Books stand partway into it.
    static var depth: CGFloat { 7 }

    var body: some View {
        VStack(spacing: 0) {
            BoardTop()
                .fill(LinearGradient(colors: [ShelfColor.edge, ShelfColor.top], startPoint: .top, endPoint: .bottom))
                .frame(height: Self.depth)
                .padding(.horizontal, 3)
            label
                .frame(minHeight: 30)
                .frame(maxWidth: .infinity)
                .background {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(ShelfColor.front)
                        .shadow(color: .black.opacity(0.2), radius: 7, y: 6)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(LinearGradient(colors: [.white.opacity(0.1), ShelfColor.edge.opacity(0.35)], startPoint: .top, endPoint: .bottom))
                }
        }
    }
}

private struct BoardTop: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX + 6, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - 6, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}
