import CoreText
import Foundation
import Observation
import UIKit

/// Fonts the reader added from Files (.ttf, .otf, .ttc). Copied into the app's own storage, grouped
/// by family, registered for the app's menus and served to the reader page from
/// `margarine://app/fonts/<file>`.
@Observable
final class FontLibrary {
    static let shared = FontLibrary()

    struct Face: Codable, Equatable, Identifiable {
        var file: String
        var weight: Int
        var italic: Bool
        var id: String { file }
    }

    struct Family: Codable, Equatable, Identifiable {
        var id: String
        var name: String
        var faces: [Face]
        /// The PostScript name of the upright regular face, for previews in SwiftUI.
        var previewName: String

        var payload: FontFacePayload {
            FontFacePayload(id: id, files: faces.map { .init(file: $0.file, weight: $0.weight, italic: $0.italic) })
        }
    }

    enum AddError: LocalizedError {
        case unreadable(String)
        var errorDescription: String? {
            switch self {
            case .unreadable(let name): "“\(name)” isn’t a font Margarine can use."
            }
        }
    }

    private(set) var families: [Family] = []

    @ObservationIgnored private var registered: Set<String> = []

    static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "Fonts", directoryHint: .isDirectory)
    }

    private static var indexURL: URL { directory.appending(path: "fonts.json") }

    init() {
        if let data = try? Data(contentsOf: Self.indexURL),
           let saved = try? JSONDecoder().decode([Family].self, from: data) {
            families = saved.filter { family in
                family.faces.allSatisfy { FileManager.default.fileExists(atPath: Self.directory.appending(path: $0.file).path) }
            }
        }
        families.forEach(register)
    }

    func family(id: String?) -> Family? {
        guard let id else { return nil }
        return families.first { $0.id == id }
    }

    /// The file the reader page asked for, if it is one of ours.
    static func fileURL(named name: String) -> URL? {
        guard !name.contains("/"), !name.hasPrefix(".") else { return nil }
        let url = directory.appending(path: name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Adds font files picked in Files. Returns the families they belong to.
    @discardableResult
    func add(_ urls: [URL]) throws -> [Family] {
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        var touched: [String] = []
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            guard let descriptors = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor],
                  let first = descriptors.first else {
                throw AddError.unreadable(url.lastPathComponent)
            }
            let font = CTFontCreateWithFontDescriptor(first, 16, nil)
            let familyName = CTFontCopyFamilyName(font) as String
            let postScript = CTFontCopyPostScriptName(font) as String
            let traits = CTFontCopyTraits(font) as? [CFString: Any] ?? [:]
            let weightTrait = (traits[kCTFontWeightTrait] as? Double) ?? 0
            let symbolic = (traits[kCTFontSymbolicTrait] as? UInt32) ?? 0
            let italic = symbolic & CTFontSymbolicTraits.traitItalic.rawValue != 0
            let file = Self.safeFileName(postScript, ext: url.pathExtension)
            try data.write(to: Self.directory.appending(path: file), options: .atomic)

            let id = Self.slug(familyName)
            let face = Face(file: file, weight: Self.cssWeight(weightTrait), italic: italic)
            if let i = families.firstIndex(where: { $0.id == id }) {
                families[i].faces.removeAll { $0.file == file || ($0.weight == face.weight && $0.italic == face.italic) }
                families[i].faces.append(face)
                if !italic && face.weight == 400 { families[i].previewName = postScript }
            } else {
                families.append(Family(id: id, name: familyName, faces: [face], previewName: postScript))
            }
            touched.append(id)
        }
        families.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        save()
        let result = families.filter { touched.contains($0.id) }
        result.forEach(register)
        return result
    }

    func remove(_ family: Family) {
        for face in family.faces {
            let url = Self.directory.appending(path: face.file)
            CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
            registered.remove(face.file)
            try? FileManager.default.removeItem(at: url)
        }
        families.removeAll { $0.id == family.id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(families) { try? data.write(to: Self.indexURL, options: .atomic) }
    }

    /// For SwiftUI previews of the font in menus.
    private func register(_ family: Family) {
        for face in family.faces where !registered.contains(face.file) {
            let url = Self.directory.appending(path: face.file)
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            registered.insert(face.file)
        }
    }

    /// Core Text weight (-1…1) → CSS weight (100…900).
    static func cssWeight(_ trait: Double) -> Int {
        let stops: [(Double, Int)] = [(-0.8, 100), (-0.6, 200), (-0.4, 300), (0, 400), (0.23, 500), (0.3, 600), (0.4, 700), (0.56, 800), (0.62, 900)]
        return stops.min(by: { abs($0.0 - trait) < abs($1.0 - trait) })?.1 ?? 400
    }

    static func slug(_ name: String) -> String {
        let s = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return String(s).split(separator: "-").joined(separator: "-")
    }

    private static func safeFileName(_ name: String, ext: String) -> String {
        let base = name.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        let e = ext.lowercased()
        return String(base) + "." + (["ttf", "otf", "ttc"].contains(e) ? e : "ttf")
    }
}
