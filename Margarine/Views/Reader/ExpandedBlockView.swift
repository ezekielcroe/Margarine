import SwiftUI

/// Full-screen view of one table, code block, image or equation: scrolls both ways and zooms, or
/// keeps to the screen's width with Fit to Width.
struct ExpandedBlockView: View {
    let block: ExpandedBlock
    let settings: ReaderSettingsPayload
    let folderRoot: URL?
    let background: Color

    @Environment(\.dismiss) private var dismiss
    @State private var controller = ReaderController()
    /// Remembered, so the next block opens the same way.
    @AppStorage("expandedFitWidth") private var fitWidth = false

    /// An image already fits the width; the rest can be wider than the screen.
    private var canFit: Bool { block.kind != "image" }

    var body: some View {
        NavigationStack {
            ReaderWebView(controller: controller, background: UIColor(background))
                .ignoresSafeArea()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if canFit {
                        ToolbarItem(placement: .topBarTrailing) {
                            Toggle(isOn: $fitWidth) {
                                Label("Fit to Width", systemImage: "arrow.right.and.line.vertical.and.arrow.left")
                            }
                            .toggleStyle(.button)
                            .accessibilityHint("Wraps and scales the \(title.lowercased()) to the width of the screen, so it doesn’t scroll sideways.")
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .onChange(of: fitWidth) { _, fit in controller.call("setFit", fit) }
        .onAppear {
            controller.schemeHandler.folderRoot = folderRoot
            controller.onEvent = { event in
                if case .copy(let text) = event { UIPasteboard.general.string = text }
            }
            controller.call("showFragment", FragmentPayload(html: block.html, kind: block.kind, settings: settings,
                                                            fit: canFit && fitWidth))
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
