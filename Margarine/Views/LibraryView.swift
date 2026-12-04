import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(\.modelContext) private var context
    @Environment(SettingsStore.self) private var store
    @Query(sort: \LibraryFolder.addedAt)
    private var folders: [LibraryFolder]

    @State private var importing = false
    @State private var path: [LibraryFolder] = []
    @State private var pendingRemoval: LibraryFolder?
    @State private var failure: Failure?
    @State private var showSettings = false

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
                    Text("Margarine reads your Markdown files where they are and never changes them.")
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
                SettingsView().preferredColorScheme(store.effectiveScheme)
            }
            .navigationDestination(for: LibraryFolder.self) { folder in
                FolderReaderView(folder: folder)
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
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
                Button("Remove, Keep Highlights") { remove(folder, deleteAnnotations: false) }
                Button("Remove and Delete Highlights", role: .destructive) { remove(folder, deleteAnnotations: true) }
            } message: { _ in
                Text("The folder and its files aren’t touched. Kept highlights come back if you add the folder again.")
            }
            .alert(failure?.title ?? "", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
                   presenting: failure) { _ in
                Button("Close", role: .cancel) {}
            } message: { failure in
                Text(failure.message)
            }
        }
        .task { ensureSampleFolder() }
    }

    private func ensureSampleFolder() {
        guard !folders.contains(where: \.isSample) else { return }
        context.insert(LibraryFolder(name: FolderAccess.sampleFolderName, bookmark: nil, isSample: true))
        try? context.save()
    }

    private func addFolder(_ url: URL) {
        let bookmark: Data
        do {
            bookmark = try FolderAccess.bookmark(for: url)
        } catch {
            failure = .add
            return
        }
        if let existing = folders.first(where: { !$0.isSample && $0.name == url.lastPathComponent && sameFolder($0, url) }) {
            path = [existing]
            return
        }
        let folder = LibraryFolder(name: url.lastPathComponent, bookmark: bookmark)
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
            context.delete(folder)
            try context.save()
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
            Image(systemName: folder.isSample ? "book.closed" : "folder")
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
            return "Continue: " + FolderScanner.title(forFileName: (last as NSString).lastPathComponent)
        }
        return folder.isSample ? "A short tour of Margarine" : "Not started"
    }
}
