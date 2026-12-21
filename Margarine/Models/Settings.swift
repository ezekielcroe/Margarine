import SwiftUI
import UIKit
import Observation

struct ReaderSettings: Codable, Equatable {
    enum Theme: String, Codable, CaseIterable, Identifiable {
        case system, light, sepia, dark, black
        var id: String { rawValue }
        var label: String {
            switch self {
            case .system: "Auto"
            case .light: "Light"
            case .sepia: "Sepia"
            case .dark: "Dark"
            case .black: "Black"
            }
        }
    }

    /// The system's own designs, then the reading fonts iOS ships to every app.
    enum Font: String, Codable, CaseIterable, Identifiable {
        case serif, sans, rounded, mono
        case charter, athelas, palatino, georgia, seravek, avenir, verdana
        var id: String { rawValue }
        var label: String {
            switch self {
            case .serif: "Serif"
            case .sans: "Sans"
            case .rounded: "Rounded"
            case .mono: "Mono"
            case .charter: "Charter"
            case .athelas: "Athelas"
            case .palatino: "Palatino"
            case .georgia: "Georgia"
            case .seravek: "Seravek"
            case .avenir: "Avenir Next"
            case .verdana: "Verdana"
            }
        }

        /// The installed family, for the fonts that aren't a system design.
        var familyName: String? {
            switch self {
            case .serif, .sans, .rounded, .mono: nil
            case .avenir: "Avenir Next"
            default: label
            }
        }

        var isSystemDesign: Bool { familyName == nil }

        var design: SwiftUI.Font.Design {
            switch self {
            case .serif, .charter, .athelas, .palatino, .georgia: .serif
            case .rounded: .rounded
            case .mono: .monospaced
            default: .default
            }
        }

        /// The font itself at a size, for previews in menus and swatches.
        func preview(size: CGFloat, weight: SwiftUI.Font.Weight = .regular) -> SwiftUI.Font {
            if let familyName { return .custom(familyName, fixedSize: size).weight(weight) }
            return .system(size: size, weight: weight, design: design)
        }
    }

    enum Mode: String, Codable, CaseIterable, Identifiable {
        case scroll, paged
        var id: String { rawValue }
        var label: String { self == .scroll ? "Scroll" : "Pages" }
    }

    /// How a page turns in page mode. With Reduce Motion on, pages change without moving.
    enum PageTurn: String, Codable, CaseIterable, Identifiable {
        case curl, slide, fade
        var id: String { rawValue }
        var label: String {
            switch self {
            case .curl: "Curl"
            case .slide: "Slide"
            case .fade: "Fade"
            }
        }
    }

    var theme: Theme = .system
    var font: Font = .serif
    var size: Double = 19
    var lineHeight: Double = 1.55
    /// Target characters per line.
    var measure: Double = 66
    var justify: Bool = false
    var mode: Mode = .scroll
    var spread: Bool = true
    var pageTurn: PageTurn = .curl
    /// Page mode: a closing page after each Markdown document, with the next one a tap away. Books
    /// have one only after their last chapter, whatever this says.
    var endPages: Bool = true
    /// Paragraph numbers in the margin.
    var paragraphNumbers: Bool = false
    /// First-line indents instead of space between paragraphs.
    var indents: Bool = false
    /// Text size follows the system's Larger Text setting (Dynamic Type) instead of `size`.
    var followSystemSize: Bool = false
    /// A font the reader added (`FontLibrary`); overrides `font` while it is installed.
    var userFontID: String?

    func resolvedTheme(_ scheme: ColorScheme) -> Theme {
        theme == .system ? (scheme == .dark ? .dark : .light) : theme
    }

    /// The body text size at the system's text size setting: 19 pt at the default, as Dynamic Type
    /// scales body text.
    static func systemSize(for typeSize: DynamicTypeSize) -> Double {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        return Double(UIFontMetrics(forTextStyle: .body).scaledValue(for: 19, compatibleWith: traits)).rounded()
    }

    func effectiveSize(_ typeSize: DynamicTypeSize) -> Double {
        followSystemSize ? min(48, max(14, Self.systemSize(for: typeSize))) : size
    }

    func payload(_ scheme: ColorScheme, contrast: Bool = false, typeSize: DynamicTypeSize = .large,
                 fontFace: FontFacePayload? = nil) -> ReaderSettingsPayload {
        ReaderSettingsPayload(
            theme: resolvedTheme(scheme).rawValue, font: fontFace == nil ? font.rawValue : "user",
            size: effectiveSize(typeSize), lineHeight: lineHeight, measure: measure, justify: justify,
            mode: mode.rawValue, spread: spread, pageTurn: pageTurn.rawValue, endPages: endPages, paragraphNumbers: paragraphNumbers, indents: indents,
            contrast: contrast, lang: Locale.preferredLanguages.first ?? "en", fontFace: fontFace
        )
    }
}

nonisolated struct ReaderSettingsPayload: Encodable, Sendable {
    var theme: String
    var font: String
    var size: Double
    var lineHeight: Double
    var measure: Double
    var justify: Bool
    var mode: String
    var spread: Bool
    var pageTurn: String
    var endPages: Bool
    var paragraphNumbers: Bool
    var indents: Bool
    /// Increase Contrast is on.
    var contrast: Bool
    /// The reader's language, for hyphenation when a document doesn't name its own.
    var lang: String
    var fontFace: FontFacePayload?
}

/// A font the reader added, as the page loads it: files served from `margarine://app/fonts/`.
nonisolated struct FontFacePayload: Encodable, Equatable, Sendable {
    struct File: Encodable, Equatable, Sendable {
        var file: String
        var weight: Int
        var italic: Bool
    }
    var id: String
    var files: [File]
}

extension ReaderSettings.Theme {
    /// Matches the page background in reader.css so there is no flash behind the web view.
    var background: Color {
        switch self {
        case .system, .light: Color(red: 1.0, green: 0.992, blue: 0.973)
        case .sepia: Color(red: 0.957, green: 0.925, blue: 0.847)
        case .dark: Color(red: 0.110, green: 0.106, blue: 0.098)
        case .black: .black
        }
    }

    var foreground: Color {
        switch self {
        case .system, .light: Color(red: 0.15, green: 0.14, blue: 0.12)
        case .sepia: Color(red: 0.26, green: 0.22, blue: 0.16)
        case .dark: Color(red: 0.90, green: 0.88, blue: 0.84)
        case .black: Color(red: 0.85, green: 0.83, blue: 0.79)
        }
    }

    var isDark: Bool { self == .dark || self == .black }
}

/// How front matter is shown. Global, so a choice made in one document carries over to the next.
struct DocumentDisplayPrefs: Codable, Equatable {
    /// The title block at the top of a document.
    var showTitleBlock = true
    /// Per field (`DocumentMeta.Field.id`): shown in the title block or not. Missing = the default:
    /// known fields shown, unknown ones hidden.
    var fieldVisibility: [String: Bool] = [:]
    /// The Files list shows each file's front-matter title under its name.
    var showFrontMatterTitles = false

    func isShown(_ field: DocumentMeta.Field) -> Bool {
        field.page && (fieldVisibility[field.id] ?? (field.role != nil))
    }

    var payload: MetaPrefsPayload { MetaPrefsPayload(show: showTitleBlock, visibility: fieldVisibility) }
}

/// Light or dark for the app around the page: the library, menus and sheets.
enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

@Observable
final class SettingsStore {
    private static let key = "readerSettings"
    private static let appearanceKey = "appearance"
    private static let documentKey = "documentDisplay"

    var documentPrefs: DocumentDisplayPrefs {
        didSet {
            if let data = try? JSONEncoder().encode(documentPrefs) { UserDefaults.standard.set(data, forKey: Self.documentKey) }
        }
    }

    var settings: ReaderSettings {
        didSet { save() }
    }

    /// Stored on its own key so older saved reader settings keep decoding.
    var appearance: Appearance {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: Self.appearanceKey) }
    }

    /// Set by the reader while it is open with an explicit theme (Light, Sepia, Dark, Black), so the
    /// chrome and sheets over the page match it. `nil` when no reader is open or its theme is Auto.
    var activeReaderScheme: ColorScheme?

    /// The one scheme applied at the root of the window.
    var effectiveScheme: ColorScheme? { activeReaderScheme ?? appearance.colorScheme }

    init() {
        // Lenient, so a setting added in a later version never resets the others.
        settings = UserDefaults.standard.data(forKey: Self.key)
            .map { LenientDecoding.decode($0, over: ReaderSettings()) } ?? ReaderSettings()
        appearance = UserDefaults.standard.string(forKey: Self.appearanceKey).flatMap(Appearance.init(rawValue:)) ?? .system
        documentPrefs = UserDefaults.standard.data(forKey: Self.documentKey)
            .map { LenientDecoding.decode($0, over: DocumentDisplayPrefs()) } ?? DocumentDisplayPrefs()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}
