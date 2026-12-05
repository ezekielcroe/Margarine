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
    @State private var path: [LibraryFolder] = []
    @State private var pendingRemoval: LibraryFolder?
    @State private var failure: Failure?
    @State private var showSettings = false
    /// Set when the reader removes the welcome tour, so it stays removed until they ask for it again.
    @AppStorage("welcomeTourRemoved") private var tourRemoved = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(folders) { folder in
                        NavigationLink(value: folder) { FolderRow(folder: folder) }
                            .swipeActions {
                                Button(role: .destructive) { pendingRemoval = folder } label: {
                                    Label("Remove", systemImage: "minus.circle")
                                }
                            }
                    }
                } footer: {
                    if !folders.isEmpty {
                        Text("Margarine reads your Markdown files where they are and never changes them.")
                    }
                }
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
            .navigationDestination(for: LibraryFolder.self) { folder in
                FolderReaderView(folder: folder)
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.folder, .epub]) { result in
                switch result {
                case .success(let url): addFolder(url)
                case .failure: failure = .add
                }
            }
            .confirmationDialog(
                "Remove “\(pendingRemoval?.name ?? "")” from your Library?",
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
        .task {
            if !tourRemoved { _ = sampleFolder() }
            Annotation.retirePointNotes(in: context)
            resolveIncomingLink()
            // Load a reader page ahead of time, once the Library is on screen, so the first folder opens quickly.
            ReaderPagePool.shared.prepare(after: .milliseconds(400))
        }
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
        if path.last?.id != folder.id { path = [folder] }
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
        path = [folder]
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
            path = [existing]
            return
        }
        let folder = LibraryFolder(name: name, bookmark: bookmark)
        folder.isBook = isBook
        context.insert(folder)
        do {
            try context.save()
            path = [folder]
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
        let name = folder.name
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
        } catch {
            // All or nothing: never leave a folder half removed, with some of its highlights gone.
            context.rollback()
            failure = Failure(title: "Couldn’t remove “\(name)”", message: "Nothing was removed. Try again.")
        }
    }
}

private struct Failure {
    var title: String
    var message: String

    static let add = Failure(title: "Couldn’t add folder",
                             message: "Margarine couldn’t get permission to read that folder. Try choosing it again in Files.")
}

private struct FolderRow: View {
    let folder: LibraryFolder

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: folder.isSample || folder.isBook ? "book.closed" : "folder")
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(folder.name).font(.body.weight(.medium))
                Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }

    private var subtitle: String {
        if let last = folder.lastDocumentPath {
            return "Continue: " + (folder.lastDocumentTitle ?? FolderScanner.title(forFileName: (last as NSString).lastPathComponent))
        }
        return folder.isSample ? "A short tour of Margarine" : "Not started"
    }
}
