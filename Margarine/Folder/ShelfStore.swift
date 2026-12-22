import Foundation
import Observation

/// What stands on each folder's shelf. The last list is read from disk at once; then the folder is
/// looked through again in the background.
@Observable
final class ShelfStore {
    static let shared = ShelfStore()

    private(set) var lists: [UUID: ShelfList] = [:]
    /// Folders that couldn't be reached and have no list from before.
    private(set) var unreachable: Set<UUID> = []

    func load(_ folder: LibraryFolder) async {
        let id = folder.id, bookmark = folder.bookmark, isSample = folder.isSample
        if lists[id] == nil, let saved = await ShelfReader.saved(id) {
            // The reader may have opened the folder, and listed it, meanwhile.
            if lists[id] == nil { lists[id] = saved }
        }
        guard !Task.isCancelled else { return }
        let found = await ShelfReader.scan(bookmark: bookmark, isSample: isSample)
        guard !Task.isCancelled else { return }
        if let found { set(found, for: id) } else if lists[id] == nil { unreachable.insert(id) }
    }

    /// The reader has just looked through the folder: no need to do it again.
    func update(_ id: UUID, tree: FolderTree) {
        guard !tree.isBook else { return }
        set(ShelfList(nodes: tree.nodes), for: id)
    }

    func forget(_ id: UUID) {
        lists[id] = nil
        unreachable.remove(id)
        Task { await ShelfReader.remove(id) }
    }

    private func set(_ list: ShelfList, for id: UUID) {
        unreachable.remove(id)
        guard lists[id] != list else { return }
        lists[id] = list
        Task { await ShelfReader.save(list, id) }
    }
}

/// The reading and the files behind `ShelfStore`, off the main thread.
nonisolated private enum ShelfReader {
    static var directory: URL { URL.cachesDirectory.appending(path: "Shelves", directoryHint: .isDirectory) }
    static func file(_ id: UUID) -> URL { directory.appending(path: "\(id.uuidString).json") }

    @concurrent static func saved(_ id: UUID) async -> ShelfList? {
        (try? Data(contentsOf: file(id))).flatMap { try? JSONDecoder().decode(ShelfList.self, from: $0) }
    }

    @concurrent static func save(_ list: ShelfList, _ id: UUID) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(list).write(to: file(id), options: .atomic)
    }

    @concurrent static func remove(_ id: UUID) async {
        try? FileManager.default.removeItem(at: file(id))
    }

    @concurrent static func scan(bookmark: Data?, isSample: Bool) async -> ShelfList? {
        guard let root = try? FolderAccess.root(bookmark: bookmark, isSample: isSample) else { return nil }
        let accessing = root.startAccessingSecurityScopedResource()
        defer { if accessing { root.stopAccessingSecurityScopedResource() } }
        guard (try? root.checkResourceIsReachable()) == true else { return nil }
        let list = ShelfList(nodes: FolderScanner.scan(root: root, openingBooks: false).nodes)
        // The tour is unpacked afresh each time it is opened: it can be caught half done.
        return isSample && list.items.isEmpty ? nil : list
    }
}
