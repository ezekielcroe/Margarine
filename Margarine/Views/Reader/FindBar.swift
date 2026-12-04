import SwiftUI

struct FindBar: View {
    @Binding var query: String
    let count: Int
    let index: Int
    let hasMore: Bool
    let onStep: (Int) -> Void
    let onDone: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find in page", text: $query)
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
        guard count > 0 else { return "No matches" }
        return "\(index + 1) of \(count)\(hasMore ? "+" : "")"
    }
}

/// Shown while text is selected.
