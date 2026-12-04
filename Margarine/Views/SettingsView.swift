import SwiftUI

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
        return "\(settings.theme.label) · \(settings.font.label) · \(Int(settings.size)) pt"
    }
}
