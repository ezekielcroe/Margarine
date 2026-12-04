import SwiftUI

/// Full-screen view of one table, code block, image or equation: scrolls both ways and zooms.
struct ExpandedBlockView: View {
    let block: ExpandedBlock
    let settings: ReaderSettingsPayload
    let folderRoot: URL?
    let background: Color

    @Environment(\.dismiss) private var dismiss
    @State private var controller = ReaderController()

    var body: some View {
        NavigationStack {
            ReaderWebView(controller: controller, background: UIColor(background))
                .ignoresSafeArea()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .onAppear {
            controller.schemeHandler.folderRoot = folderRoot
            controller.onEvent = { event in
                if case .copy(let text) = event { UIPasteboard.general.string = text }
            }
            controller.call("showFragment", FragmentPayload(html: block.html, kind: block.kind, settings: settings))
        }
    }

    private var title: String {
        switch block.kind {
        case "table": "Table"
        case "code": "Code"
        case "image": "Image"
        default: "Equation"
        }
    }
}
