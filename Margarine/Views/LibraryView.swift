import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(\.modelContext) private var context
    @Environment(SettingsStore.self) private var store
    @Environment(DeepLinkRouter.self) private var router
    @Query(sort: \LibraryFolder.addedAt)
    private var folders: [LibraryFolder]

    @State private var importing = false
    @State private var path: [ReaderTarget] = []
    @State private var pendingRemoval: LibraryFolder?
    @State private var failure: Failure?
    @State private var showSettings = false
    /// Set when the reader removes the welcome tour, so it stays removed until they ask for it again.
    @AppStorage("welcomeTourRemoved") private var tourRemoved = false
    /// What on the shelves the reader opens out of, and closes back into.
    @Namespace private var zoom
    /// Where the open reader has moved on to, once that isn't where it was opened from.
    @State private var movedTo: (opening: UUID, place: ShelfPlace)?
    @State private var scroll = ScrollPosition(edge: .top)

    /// The folder or book read last: it has the ribbon, and its shelf comes first. Not once it is finished.
    private var current: LibraryFolder? {
        folders.filter { $0.lastDocumentPath != nil && !$0.isFinished }.max { ($0.lastOpenedAt ?? .distantPast) < ($1.lastOpenedAt ?? .distantPast) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                let cloths = Cloth.assigned(to: folders.filter { !$0.isBook }.map { ($0.id, $0.name) })
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(shelves) { shelf in
                        switch shelf {
                        case .folder(let folder):
                            FolderShelf(folder: folder, cloth: cloths[folder.id] ?? .default, isCurrent: folder.id == current?.id, zoom: zoom,
                                        onOpen: { open(folder, item: $0) }, onRemove: { pendingRemoval = folder })
                        case .books(let books):
                            BookShelf(books: books, currentID: books.first { $0.id == current?.id }?.id, zoom: zoom,
                                      onOpen: { open($0) }, onRemove: { pendingRemoval = $0 })
                        }
                    }
                    if !folders.isEmpty {
                        Text("Margarine reads your files where they are and never changes them.")
                            .font(.footnote)
                            .foregroundStyle(ShelfColor.quietInk)
                            .padding(.horizontal, 6)
                            .padding(.top, 8)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }
            .scrollPosition($scroll)
            .background {
                LinearGradient(colors: [ShelfColor.wallTop, ShelfColor.wallFoot], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }
            .overlay {
                if folders.isEmpty {
                    ContentUnavailableView {
                        Label("No folders yet", systemImage: "books.vertical")
                    } description: {
                        Text("Add a folder of Markdown files, or an EPUB book, from Files. Margarine reads them where they are and never changes them.")
                    } actions: {
                        Button("Add Folder", systemImage: "folder.badge.plus") { importing = true }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Margarine")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                        .keyboardShortcut(",", modifiers: .command)
                        .help("Settings")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { importing = true } label: { Label("Add Folder", systemImage: "folder.badge.plus") }
                        .help("Add folder")
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(onShowTour: showTour).preferredColorScheme(store.effectiveScheme)
            }
            .navigationDestination(for: ReaderTarget.self) { target in
                FolderReaderView(folder: target.folder, item: target.item)
                    .navigationTransition(.zoom(sourceID: movedTo?.opening == target.opening ? movedTo?.place ?? target.place : target.place, in: zoom))
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.folder, .epub]) { result in
                switch result {
                case .success(let url): addFolder(url)
                case .failure: failure = .add
                }
            }
            .confirmationDialog(
                "Remove “\(pendingRemoval?.displayTitle ?? "")” from your Library?",
                isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
                titleVisibility: .visible,
                presenting: pendingRemoval
            ) { folder in
                if folder.isSample {
                    // Its highlights belong to this copy of the tour; a new one starts fresh.
                    Button("Remove Welcome Tour", role: .destructive) { remove(folder, deleteAnnotations: true) }
                } else {
                    Button("Remove, Keep Highlights") { remove(folder, deleteAnnotations: false) }
                    Button("Remove and Delete Highlights", role: .destructive) { remove(folder, deleteAnnotations: true) }
                }
            } message: { folder in
                if folder.isSample {
                    Text("Any highlights you made in the tour are deleted with it. You can bring the tour back any time from Settings.")
                } else if folder.isBook {
                    Text("The book’s file isn’t touched. Kept highlights come back if you add the book again.")
                } else {
                    Text("The folder and its files aren’t touched. Kept highlights come back if you add the folder again.")
                }
            }
            .alert(failure?.title ?? "", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
                   presenting: failure) { _ in
                Button("Close", role: .cancel) {}
            } message: { failure in
                Text(failure.message)
            }
        }
        .onChange(of: router.incoming) { _, _ in resolveIncomingLink() }
        // Reading on moves the place the reader will close back into, and brings its shelf to the top.
        .onChange(of: path.last.map { ReadingPlace(opening: $0.opening, document: $0.folder.lastDocumentPath) }) { old, new in
            // Opening a reader changes this too, but then it is still where it was opened from.
            guard let target = path.last, old?.opening == new?.opening else { return }
            movedTo = (target.opening, place(in: target.folder))
            scroll.scrollTo(edge: .top)
        }
        .task {
            if !tourRemoved { _ = sampleFolder() }
            Annotation.retirePointNotes(in: context)
            resolveIncomingLink()
            // Load a reader page ahead of time, once the Library is on screen, so the first folder opens quickly.
            ReaderPagePool.shared.prepare(after: .milliseconds(400))
        }
    }

    /// The shelf being read from, the other folders in the order they were added, then the books.
    private var shelves: [LibraryShelf] {
        let books = folders.filter(\.isBook)
        var shelves = folders.filter { !$0.isBook }.map(LibraryShelf.folder)
        if !books.isEmpty { shelves.append(.books(books)) }
        if let current, let index = shelves.firstIndex(where: { $0.holds(current) }) {
            shelves.insert(shelves.remove(at: index), at: 0)
        }
        return shelves
    }

    /// Opens a folder where it was left, or at one of the items on its shelf.
    private func open(_ folder: LibraryFolder, item: String? = nil) {
        let place = item.map { ShelfPlace(folderID: folder.id, item: $0) } ?? place(in: folder)
        path = [ReaderTarget(folder: folder, item: item, place: place)]
    }

    /// Where the folder was left, or its start, as something on its shelf.
    private func place(in folder: LibraryFolder) -> ShelfPlace {
        guard !folder.isBook, let list = ShelfStore.shared.lists[folder.id] else { return ShelfPlace(folderID: folder.id, item: nil) }
        let item = folder.lastDocumentPath.flatMap(list.item(holding:)) ?? list.items.first { $0.kind != .divider }
        return ShelfPlace(folderID: folder.id, item: item?.id)
    }

    /// Opens the folder a link points to; its reader then goes to the place. A folder removed and
    /// added again has a new ID, so the folder's name is tried when the ID isn't found.
    private func resolveIncomingLink() {
        guard var link = router.incoming else { return }
        router.incoming = nil
        let folder = folders.first(where: { $0.id == link.folderID })
            ?? folders.first(where: { $0.name == link.folderName && !$0.isSample })
            ?? (link.folderName == FolderAccess.sampleFolderName ? folders.first(where: \.isSample) : nil)
        guard let folder else {
            failure = Failure(title: "Folder not in your Library",
                              message: "This link is to “\(link.folderName ?? "a folder")”, which isn’t in your Library on this iPhone. Add the folder, then open the link again.")
            return
        }
        link.folderID = folder.id
        showSettings = false
        router.pending = link
        if path.last?.folder.id != folder.id { open(folder) }
    }

    /// The welcome tour's folder, added to the Library if it isn't there.
    private func sampleFolder() -> LibraryFolder? {
        if let existing = folders.first(where: \.isSample) { return existing }
        let folder = LibraryFolder(name: FolderAccess.sampleFolderName, bookmark: nil, isSample: true)
        context.insert(folder)
        do {
            try context.save()
            return folder
        } catch {
            context.rollback()
            return nil
        }
    }

    /// From Settings: brings the tour back if it was removed, and opens it.
    private func showTour() {
        tourRemoved = false
        showSettings = false
        guard let folder = sampleFolder() else {
            failure = Failure(title: "Couldn’t add the welcome tour", message: "Margarine couldn’t save it to your Library. Try again.")
            return
        }
        open(folder)
    }

    private func addFolder(_ url: URL) {
        let bookmark: Data
        do {
            bookmark = try FolderAccess.bookmark(for: url)
        } catch {
            failure = .add
            return
        }
        let isBook = FolderScanner.isBook(url.lastPathComponent) && !url.hasDirectoryPath
        let name = isBook ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
        if let existing = folders.first(where: { !$0.isSample && $0.name == name && sameFolder($0, url) }) {
            open(existing)
            return
        }
        let folder = LibraryFolder(name: name, bookmark: bookmark)
        folder.isBook = isBook
        context.insert(folder)
        do {
            try context.save()
            open(folder)
        } catch {
            context.rollback()
            failure = Failure(title: "Couldn’t add folder", message: "Margarine couldn’t save it to your Library. Try again.")
        }
    }

    private func sameFolder(_ folder: LibraryFolder, _ url: URL) -> Bool {
        guard let bookmark = folder.bookmark, let resolved = try? FolderAccess.resolve(bookmark).url else { return false }
        return resolved.standardizedFileURL == url.standardizedFileURL
    }

    private func remove(_ folder: LibraryFolder, deleteAnnotations: Bool) {
        let name = folder.displayTitle
        let folderID = folder.id
        do {
            if deleteAnnotations {
                let id = folder.id
                try context.delete(model: Annotation.self, where: #Predicate { $0.folderID == id })
                try context.delete(model: DocumentState.self, where: #Predicate { $0.folderID == id })
            }
            let wasSample = folder.isSample
            context.delete(folder)
            try context.save()
            if wasSample { tourRemoved = true }
            CoverStore.shared.forget(folderID)
            ShelfStore.shared.forget(folderID)
        } catch {
            // All or nothing: never leave a folder half removed, with some of its highlights gone.
            context.rollback()
            failure = Failure(title: "Couldn’t remove “\(name)”", message: "Nothing was removed. Try again.")
        }
    }
}

/// What the reader opens: a folder where it was left, or a document or book in it.
private struct ReaderTarget: Hashable {
    let folder: LibraryFolder
    let item: String?
    /// What it opens out of.
    let place: ShelfPlace
    /// Each opening is its own, also of the same item.
    let opening = UUID()
}

/// Which document an open reader is on.
private struct ReadingPlace: Equatable {
    let opening: UUID
    let document: String?
}

private enum LibraryShelf: Identifiable {
    case folder(LibraryFolder)
    case books([LibraryFolder])

    var id: String {
        switch self {
        case .folder(let folder): folder.id.uuidString
        case .books: "books"
        }
    }

    func holds(_ folder: LibraryFolder) -> Bool {
        switch self {
        case .folder(let own): own.id == folder.id
        case .books: folder.isBook
        }
    }
}

private struct Failure {
    var title: String
    var message: String

    static let add = Failure(title: "Couldn’t add folder",
                             message: "Margarine couldn’t get permission to read that folder. Try choosing it again in Files.")
}
