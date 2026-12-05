import SwiftUI
import UniformTypeIdentifiers

/// App settings, from the Library. The reader's own Aa panel covers the same reading options with
/// the page in view; this is the place to find them without a document open, plus the appearance of
/// the app itself.
struct SettingsView: View {
    @Environment(SettingsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Opens the welcome tour, adding it back to the Library if it was removed.
    var onShowTour: () -> Void = {}

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                Section {
                    Picker("Appearance", selection: $store.appearance) {
                        ForEach(Appearance.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                } header: {
                    Text("Appearance")
                } footer: {
                    Text("Light or dark for the library and menus. The reading theme follows it when the theme is set to Auto.")
                }

                Section("Reading") {
                    NavigationLink {
                        ReadingOptionsForm()
                            .navigationTitle("Text and layout")
                            .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        LabeledContent("Text and layout", value: readingSummary)
                    }
                }

                Section {
                    Toggle("Front-matter titles", isOn: $store.documentPrefs.showFrontMatterTitles)
                } header: {
                    Text("Files list")
                } footer: {
                    Text("Shows the title from each file’s front matter under its file name. Margarine reads the start of every downloaded file in the folder to find them.")
                }

                AutoExportSection()

                Section {
                    Button("Show Welcome Tour", systemImage: "book.closed") { onShowTour() }
                } footer: {
                    Text("A short tour of reading, highlights and Markdown flavours. It’s added back to your Library if you removed it.")
                }

                Section {
                    LabeledContent("Version", value: Bundle.main.displayVersion)
                } header: {
                    Text("About")
                } footer: {
                    Text("Margarine reads your Markdown files where they are and never changes them. Highlights and bookmarks stay on this iPhone until you export them.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var readingSummary: String {
        let settings = store.settings
        let size = settings.followSystemSize ? "System size" : "\(Int(settings.size)) pt"
        return "\(settings.theme.label) · \(settings.fontLabel) · \(size)"
    }
}

/// Settings for keeping an up-to-date Markdown export of each folder's annotations in a chosen folder.
private struct AutoExportSection: View {
    @State private var choosing = false
    @State private var failure: String?
    private var auto: AutoExport { AutoExport.shared }

    var body: some View {
        @Bindable var auto = auto
        Section {
            Toggle("Export automatically", isOn: $auto.enabled)
            if auto.enabled {
                Button { choosing = true } label: {
                    LabeledContent("Export folder", value: auto.destinationName ?? "Choose…")
                }
                if let error = auto.lastError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Annotations")
        } footer: {
            Text("Keeps a Markdown file of each folder’s highlights and notes in a folder you choose, such as an Obsidian vault, updated a moment after every change. Margarine replaces the file each time, so edits made to it elsewhere are lost.")
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            do { try auto.setDestination(url) } catch { failure = "Margarine couldn’t get permission to write to that folder." }
        }
        .alert("Couldn’t use that folder", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }
}
