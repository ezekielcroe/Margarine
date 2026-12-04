import SwiftUI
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

    enum Font: String, Codable, CaseIterable, Identifiable {
        case serif, sans, rounded, mono
        var id: String { rawValue }
        var label: String {
            switch self {
            case .serif: "Serif"
            case .sans: "Sans"
            case .rounded: "Rounded"
            case .mono: "Mono"
            }
        }
        var design: SwiftUI.Font.Design {
            switch self {
            case .serif: .serif
            case .sans: .default
            case .rounded: .rounded
            case .mono: .monospaced
            }
        }
    }

    enum Mode: String, Codable, CaseIterable, Identifiable {
        case scroll, paged
        var id: String { rawValue }
        var label: String { self == .scroll ? "Scroll" : "Pages" }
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

    func resolvedTheme(_ scheme: ColorScheme) -> Theme {
        theme == .system ? (scheme == .dark ? .dark : .light) : theme
    }

    func payload(_ scheme: ColorScheme) -> ReaderSettingsPayload {
        ReaderSettingsPayload(
            theme: resolvedTheme(scheme).rawValue, font: font.rawValue, size: size,
            lineHeight: lineHeight, measure: measure, justify: justify, mode: mode.rawValue, spread: spread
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

    init() {}

    // Tolerant decoding, so adding a preference later never resets the others.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        showTitleBlock = try c.decodeIfPresent(Bool.self, forKey: .showTitleBlock) ?? true
        fieldVisibility = try c.decodeIfPresent([String: Bool].self, forKey: .fieldVisibility) ?? [:]
        showFrontMatterTitles = try c.decodeIfPresent(Bool.self, forKey: .showFrontMatterTitles) ?? false
    }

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
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode(ReaderSettings.self, from: data) {
            settings = decoded
        } else {
            settings = ReaderSettings()
        }
        appearance = UserDefaults.standard.string(forKey: Self.appearanceKey).flatMap(Appearance.init(rawValue:)) ?? .system
        documentPrefs = UserDefaults.standard.data(forKey: Self.documentKey)
            .flatMap { try? JSONDecoder().decode(DocumentDisplayPrefs.self, from: $0) } ?? DocumentDisplayPrefs()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}
