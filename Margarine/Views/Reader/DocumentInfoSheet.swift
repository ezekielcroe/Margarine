import SwiftUI

// MARK: - Document info

/// Everything in the document's front matter, with a choice per field of whether the title block
/// shows it. The choices are global, so they carry over to the next document.
struct DocumentInfoSheet: View {
    let meta: DocumentMeta?

    @Environment(SettingsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var showRaw = false

    var body: some View {
        NavigationStack {
            Group {
                if let meta, !meta.raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    form(meta)
                } else {
                    ContentUnavailableView {
                        Label("No front matter", systemImage: "doc.text")
                    } description: {
                        Text("This document doesn’t start with a metadata block between --- lines, so there are no details to show.")
                    }
                }
            }
            .navigationTitle("Document info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func form(_ meta: DocumentMeta) -> some View {
        @Bindable var store = store
        let pageFields = Array(meta.fields.filter(\.page).enumerated())
        let otherFields = Array(meta.fields.filter { !$0.page }.enumerated())
        return Form {
            Section {
                Toggle("Show title block", isOn: $store.documentPrefs.showTitleBlock)
                if !store.documentPrefs.fieldVisibility.isEmpty {
                    Button("Reset fields to defaults") { store.documentPrefs.fieldVisibility = [:] }
                        .disabled(!store.documentPrefs.showTitleBlock)
                }
            } footer: {
                Text("Applies to every document. Tap the title block on the page to come back here.")
            }

            if !pageFields.isEmpty {
                Section {
                    ForEach(pageFields, id: \.offset) { _, field in
                        Toggle(isOn: visibility(field)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(field.label).font(.subheadline.weight(.semibold))
                                Text(field.display)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(4)
                            }
                        }
                    }
                } header: {
                    Text("On the page")
                } footer: {
                    Text("Your choices carry over to every document with these fields.")
                }
                .disabled(!store.documentPrefs.showTitleBlock)
            }

            if !otherFields.isEmpty {
                Section {
                    ForEach(otherFields, id: \.offset) { _, field in
                        LabeledContent(field.label) {
                            Text(field.display).multilineTextAlignment(.trailing).lineLimit(4)
                        }
                    }
                } header: {
                    Text("Other details")
                } footer: {
                    if meta.lang != nil || meta.dir != nil {
                        Text("The language sets hyphenation, and the text direction sets which way lines run.")
                    }
                }
            }

            Section {
                DisclosureGroup("As written in the file", isExpanded: $showRaw) {
                    Text(meta.raw)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } footer: {
                if meta.partial {
                    Text("Some lines couldn’t be read as fields. They’re shown here as written.")
                }
            }
        }
    }

    private func visibility(_ field: DocumentMeta.Field) -> Binding<Bool> {
        Binding(
            get: { store.documentPrefs.isShown(field) },
            set: { store.documentPrefs.fieldVisibility[field.id] = $0 }
        )
    }
}
