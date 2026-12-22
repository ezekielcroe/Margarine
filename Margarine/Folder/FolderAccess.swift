import Foundation

enum FolderAccessError: LocalizedError {
    case missingBookmark
    case noSamples

    var errorDescription: String? {
        switch self {
        case .missingBookmark: "Margarine lost access to this folder. Remove it and add it again to restore access."
        case .noSamples: "The sample documents are missing from this copy of Margarine."
        }
    }
}

/// Security-scoped access to user folders, plus the built-in sample folder.
enum FolderAccess {
    static func bookmark(for url: URL) throws -> Data {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    nonisolated static func resolve(_ bookmark: Data) throws -> (url: URL, isStale: Bool) {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        return (url, stale)
    }

    /// The file a page may load from the open folder (`margarine://folder/<path>`), or `nil` when the
    /// path is empty or leads outside the folder the user chose.
    nonisolated static func file(atRelativePath path: String, in root: URL) -> URL? {
        let root = root.standardizedFileURL
        let relative = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !relative.isEmpty else { return nil }
        let candidate = root.appending(path: relative).standardizedFileURL
        let rootPath = root.path(percentEncoded: false)
        guard candidate.path(percentEncoded: false).hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/") else { return nil }
        return candidate
    }

    nonisolated static let sampleFolderName = "Welcome to Margarine"

    nonisolated private static func sampleRoot() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "Samples", directoryHint: .isDirectory)
            .appending(path: sampleFolderName, directoryHint: .isDirectory)
    }

    /// Where a Library entry is, for a look at it from outside the reader. The samples are unpacked
    /// only if they never were: the reader may be using them.
    nonisolated static func root(bookmark: Data?, isSample: Bool) throws -> URL {
        if let bookmark { return try resolve(bookmark).url }
        guard isSample else { throw FolderAccessError.missingBookmark }
        let root = try sampleRoot()
        return FileManager.default.fileExists(atPath: root.path(percentEncoded: false)) ? root : try installSamples()
    }

    /// Sample documents ship in the bundle as `Sample__<dir>__<file>.md` (the resource build
    /// flattens folders) and are unpacked into Application Support on each launch.
    nonisolated static func installSamples() throws -> URL {
        let fm = FileManager.default
        let root = try sampleRoot()

        let sources = bundleFiles().filter { $0.lastPathComponent.hasPrefix("Sample__") }
        guard !sources.isEmpty else { throw FolderAccessError.noSamples }

        if fm.fileExists(atPath: root.path(percentEncoded: false)) {
            try fm.removeItem(at: root)
        }
        for source in sources {
            let relative = source.lastPathComponent
                .dropFirst("Sample__".count)
                .replacingOccurrences(of: "__", with: "/")
            let destination = root.appending(path: relative)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: destination)
        }
        return root
    }

    nonisolated private static func bundleFiles() -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: Bundle.main.bundleURL, includingPropertiesForKeys: nil) else { return [] }
        return enumerator.compactMap { $0 as? URL }
    }
}
