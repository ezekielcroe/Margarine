import SwiftUI

/// A ready-made look: colours, a font and the spacing that suits it. Choosing one sets those
/// settings; each can then be changed on its own. Text size, line length and scroll or pages are the
/// reader's own and stay as they are.
struct ReadingStyle: Identifiable, Equatable {
    let id: String
    let theme: ReaderSettings.Theme
    let font: ReaderSettings.Font
    let lineHeight: Double
    var justify = false
    var indents = false

    var label: String { id }

    static let all: [ReadingStyle] = [
        .init(id: "Original", theme: .system, font: .serif, lineHeight: 1.55),
        .init(id: "Paper", theme: .sepia, font: .charter, lineHeight: 1.5, justify: true, indents: true),
        .init(id: "Plain", theme: .light, font: .sans, lineHeight: 1.6),
        .init(id: "Calm", theme: .sepia, font: .athelas, lineHeight: 1.75),
        .init(id: "Night", theme: .black, font: .georgia, lineHeight: 1.65),
    ]
}

extension ReaderSettings {
    /// The style these settings are, if none of its parts has been changed since.
    var style: ReadingStyle? {
        guard userFont == nil else { return nil }
        return ReadingStyle.all.first {
            $0.theme == theme && $0.font == font && abs($0.lineHeight - lineHeight) < 0.001
                && $0.justify == justify && $0.indents == indents
        }
    }

    mutating func apply(_ style: ReadingStyle) {
        theme = style.theme
        font = style.font
        userFontID = nil
        lineHeight = style.lineHeight
        justify = style.justify
        indents = style.indents
    }
}
