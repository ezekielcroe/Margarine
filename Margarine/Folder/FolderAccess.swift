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

    static func resolve(_ bookmark: Data) throws -> (url: URL, isStale: Bool) {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        return (url, stale)
    }

    static let sampleFolderName = "Welcome to Margarine"

    /// Sample documents ship in the bundle as `Sample__<dir>__<file>.md` (the resource build
    /// flattens folders) and are unpacked into Application Support on each launch.
    static func installSamples() throws -> URL {
        let fm = FileManager.default
        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let root = support.appending(path: "Samples", directoryHint: .isDirectory)
            .appending(path: sampleFolderName, directoryHint: .isDirectory)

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

    private static func bundleFiles() -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: Bundle.main.bundleURL, includingPropertiesForKeys: nil) else { return [] }
        return enumerator.compactMap { $0 as? URL }
    }
}
