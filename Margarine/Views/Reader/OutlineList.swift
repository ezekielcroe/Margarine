import SwiftUI

// MARK: - Headings

struct OutlineList: View {
    let headings: [RenderInfo.Heading]
    /// Opens Document info; `nil` when the document has no front matter.
    var onInfo: (() -> Void)? = nil
    let onSelect: (RenderInfo.Heading) -> Void

    var body: some View {
        if headings.isEmpty && onInfo == nil {
            ContentUnavailableView("No headings", systemImage: "list.bullet", description: Text("This document has no headings to jump between."))
        } else {
            let minLevel = headings.map(\.level).min() ?? 1
            List {
                if let onInfo {
                    Button(action: onInfo) {
                        Label("Document info", systemImage: "info.circle")
                            .foregroundStyle(Color.primary)
                    }
                }
                ForEach(headings, id: \.self) { heading in
                    Button { onSelect(heading) } label: {
                        Text(heading.text)
                            .foregroundStyle(Color.primary)
                            .fontWeight(heading.level == minLevel ? .semibold : .regular)
                            .padding(.leading, CGFloat(heading.level - minLevel) * 14)
                    }
                }
                if headings.isEmpty {
                    Text("This document has no headings.")
                        .foregroundStyle(Color.secondary)
                }
            }
            .listStyle(.plain)
        }
    }
}
