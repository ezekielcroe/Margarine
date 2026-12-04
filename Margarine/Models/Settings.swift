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

@Observable
final class SettingsStore {
    private static let key = "readerSettings"

    var settings: ReaderSettings {
        didSet { save() }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode(ReaderSettings.self, from: data) {
            settings = decoded
        } else {
            settings = ReaderSettings()
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}
