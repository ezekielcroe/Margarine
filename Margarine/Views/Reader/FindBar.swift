import SwiftUI

struct FindBar: View {
    @Binding var query: String
    @Binding var scope: FindScope
    /// Results for a folder or notes search (the page's own count is used in the document).
    var scopeCount: Int? = nil
    let count: Int
    let index: Int
    let hasMore: Bool
    let onStep: (Int) -> Void
    let onDone: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 2) {
            HStack(spacing: 6) {
                Menu {
                    Picker("Search", selection: $scope) {
                        ForEach(FindScope.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
                    }
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: scope == .document ? "magnifyingglass" : scope.symbol)
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Search in: \(scope.label)")
                TextField(scope.prompt, text: $query)
                    .textFieldStyle(.plain)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($focused)
                    .onSubmit { focused = false } // put the keyboard away to see the page
                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text(status)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.06), in: Capsule())

            if scope == .document {
                Button { onStep(-1) } label: {
                    Image(systemName: "chevron.up").frame(width: 44, height: 44)
                }
                .disabled(count == 0)
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .accessibilityLabel("Previous match")
                Button { onStep(1) } label: {
                    Image(systemName: "chevron.down").frame(width: 44, height: 44)
                }
                .disabled(count == 0)
                .keyboardShortcut("g", modifiers: .command)
                .accessibilityLabel("Next match")
            }
            Button("Done", action: onDone)
                .fontWeight(.semibold)
                .frame(minHeight: 44)
                .padding(.horizontal, 6)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.leading, 6)
        .padding(.trailing, 4)
        .padding(.vertical, 2)
        .glassEffect(.regular, in: .capsule)
        .onAppear { focused = true }
    }

    private var status: String {
        if scope != .document {
            guard let scopeCount else { return "" }
            return scopeCount == 0 ? "No results" : "\(scopeCount) result\(scopeCount == 1 ? "" : "s")"
        }
        guard count > 0 else { return "No matches" }
        return "\(index + 1) of \(count)\(hasMore ? "+" : "")"
    }
}

/// Shown while text is selected.
