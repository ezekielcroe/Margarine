import SwiftUI

// MARK: - Flavour

struct FlavourSheet: View {
    let info: RenderInfo
    @State var documentChoice: String
    @State var folderChoice: String
    @State var repairsEnabled: Bool
    let onApply: (_ document: String, _ folder: String, _ repairs: Bool) -> Void
    let onGoToLine: (Int) -> Void

    @Environment(\.dismiss) private var dismiss

    private static let options: [(id: String, name: String)] = [
        ("auto", "Automatic"),
        ("gfm", "GitHub Markdown"),
        ("obsidian", "Obsidian"),
        ("chat", "AI chat export"),
        ("commonmark", "CommonMark (strict)"),
    ]

    private static func repairTitle(_ kind: String) -> String {
        switch kind {
        case "unclosed-fence": "Unclosed code block"
        case "heading-space": "Heading without a space"
        case "link-case": "Link capitalisation"
        default: "Fix"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Reading as", value: info.flavourName)
                    if info.choice == "auto" {
                        ForEach(info.reasons, id: \.self) { reason in
                            Label(reason, systemImage: "checkmark")
                                .font(.footnote)
                                .foregroundStyle(Color.secondary)
                        }
                    }
                } footer: {
                    Text(info.choice == "auto"
                         ? "Detected automatically\(info.confidence == "strong" ? " with high confidence" : info.confidence == "likely" ? "" : " (no specific signs found)")."
                         : "Set by you. Automatic detection suggests \(Self.name(info.detected)).")
                }

                Section {
                    Picker("This document", selection: $documentChoice) {
                        ForEach(Self.options, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    Picker("Whole folder", selection: $folderChoice) {
                        ForEach(Self.options, id: \.id) { Text($0.name).tag($0.id) }
                    }
                } footer: {
                    Text("The folder setting applies to documents that don’t have their own.")
                }

                Section {
                    Toggle("Fix minor Markdown mistakes", isOn: $repairsEnabled)
                    ForEach(info.repairs, id: \.self) { repair in
                        Button { onGoToLine(repair.line) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(Self.repairTitle(repair.kind)).font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text("Line \(repair.line + 1)").font(.caption.monospacedDigit()).foregroundStyle(Color.secondary)
                                }
                                Text(repair.detail).font(.footnote).foregroundStyle(Color.secondary)
                            }
                            .foregroundStyle(Color.primary)
                        }
                    }
                } footer: {
                    Text(info.repairs.isEmpty
                         ? "No fixes were needed for this document."
                         : "Fixes only change how the document is displayed. Your file is never modified.")
                }
            }
            .navigationTitle("Markdown Flavour")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onApply(documentChoice, folderChoice, repairsEnabled)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private static func name(_ id: String) -> String {
        options.first { $0.id == id }?.name ?? id
    }
}
