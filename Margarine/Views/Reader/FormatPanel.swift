import SwiftUI

// MARK: - Reading settings

/// The five reading themes as swatches, each showing its own text colour.
struct ThemePicker: View {
    @Binding var theme: ReaderSettings.Theme
    var font: ReaderSettings.Font

    var body: some View {
        HStack(spacing: 4) {
            ForEach(ReaderSettings.Theme.allCases) { option in
                let selected = theme == option
                Button { theme = option } label: {
                    VStack(spacing: 6) {
                        Circle()
                            .fill(option == .system
                                  ? AnyShapeStyle(LinearGradient(colors: [ReaderSettings.Theme.light.background, ReaderSettings.Theme.dark.background],
                                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                                  : AnyShapeStyle(option.background))
                            .frame(width: 44, height: 44)
                            .overlay {
                                Text("Aa")
                                    .font(.system(size: 15, weight: .medium, design: font.design))
                                    .foregroundStyle(option == .system ? Color.primary : option.foreground)
                            }
                            .overlay(Circle().strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.3),
                                                           lineWidth: selected ? 2.5 : 1))
                        Text(option.label)
                            .font(.caption)
                            .foregroundStyle(selected ? Color.primary : Color.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(option.label) theme")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// Every reading option, as a form. Used from Settings.
struct ReadingOptionsForm: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Theme") {
                ThemePicker(theme: $store.settings.theme, font: store.settings.font)
                    .padding(.vertical, 4)
            }
            Section("Text") {
                Picker("Font", selection: $store.settings.font) {
                    ForEach(ReaderSettings.Font.allCases) { Text($0.label).tag($0) }
                }
                Stepper(value: $store.settings.size, in: 14...30, step: 1) {
                    LabeledContent("Size", value: "\(Int(store.settings.size)) pt")
                }
            }
            ReadingLayoutRows()
        }
    }
}

/// Spacing, measure and layout: shared by the Format panel and Settings.
private struct ReadingLayoutRows: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Section("Layout") {
            Picker("Reading mode", selection: $store.settings.mode) {
                ForEach(ReaderSettings.Mode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if store.settings.mode == .paged {
                Toggle("Two pages on wide screens", isOn: $store.settings.spread)
            }
            VStack(alignment: .leading) {
                LabeledContent("Line spacing", value: String(format: "%.2f", store.settings.lineHeight))
                Slider(value: $store.settings.lineHeight, in: 1.2...2.0, step: 0.05)
                    .accessibilityLabel("Line spacing")
            }
            VStack(alignment: .leading) {
                LabeledContent("Line length", value: "\(Int(store.settings.measure)) characters")
                Slider(value: $store.settings.measure, in: 40...100, step: 2)
                    .accessibilityLabel("Line length")
            }
            Toggle("Justify text", isOn: $store.settings.justify)
        }
        Section {
            Toggle("Title block", isOn: $store.documentPrefs.showTitleBlock)
        } header: {
            Text("Front matter")
        } footer: {
            Text("Shows the title, author, date and tags from a document’s front matter at the top of the page.")
        }
    }
}

/// The Aa panel in the reader: a short sheet that leaves the page visible and live above it, like a
/// book's display settings. The most-used controls fit the short height; drag up for the rest.
struct FormatPanel: View {
    /// Height of the short detent: the rows above the divider fit in it.
    static let compactHeight: CGFloat = 352

    /// The document's Markdown flavour, e.g. "GFM · 1 fix"; nil before a document has rendered.
    var flavour: String?
    var onFlavour: () -> Void = {}

    @Environment(SettingsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var brightness: Double = 0.5

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                Section {
                    // Brightness
                    HStack(spacing: 12) {
                        Image(systemName: "sun.min").foregroundStyle(.secondary)
                        Slider(value: Binding(get: { brightness }, set: { value in
                            brightness = value
                            ScreenBrightness.set(value)
                        }), in: 0...1)
                        .accessibilityLabel("Brightness")
                        Image(systemName: "sun.max").foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)

                    // Size and font
                    HStack(spacing: 10) {
                        HStack(spacing: 0) {
                            Button { step(-1) } label: {
                                Image(systemName: "textformat.size.smaller")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .disabled(store.settings.size <= 14)
                            .accessibilityLabel("Smaller text")
                            Text("\(Int(store.settings.size))")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 28)
                                .accessibilityHidden(true)
                            Button { step(1) } label: {
                                Image(systemName: "textformat.size.larger")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .disabled(store.settings.size >= 30)
                            .accessibilityLabel("Larger text")
                        }
                        .buttonStyle(.borderless)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                        .accessibilityElement(children: .contain)
                        .accessibilityValue("\(Int(store.settings.size)) points")

                        Menu {
                            Picker("Font", selection: $store.settings.font) {
                                ForEach(ReaderSettings.Font.allCases) { font in
                                    Text(font.label).font(.system(.body, design: font.design)).tag(font)
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(store.settings.font.label)
                                    .font(.system(.body, design: store.settings.font.design))
                                Image(systemName: "chevron.up.chevron.down").font(.caption)
                            }
                            .foregroundStyle(Color.primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                        .accessibilityLabel("Font: \(store.settings.font.label)")
                    }

                    ThemePicker(theme: $store.settings.theme, font: store.settings.font)
                        .padding(.vertical, 2)
                }
                .listRowSeparator(.hidden)

                if let flavour {
                    Section {
                        Button(action: onFlavour) {
                            LabeledContent("Markdown flavour") {
                                HStack(spacing: 6) {
                                    Text(flavour)
                                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .foregroundStyle(Color.primary)
                    } header: {
                        Text("This document")
                    } footer: {
                        Text("How Margarine reads this file’s Markdown, and any fixes it made.")
                    }
                }

                ReadingLayoutRows()
            }
            .contentMargins(.top, 0, for: .scrollContent)
            .navigationTitle("Format")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear { brightness = ScreenBrightness.current ?? brightness }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification)) { _ in
            if let value = ScreenBrightness.current { brightness = value }
        }
    }

    private func step(_ delta: Double) {
        store.settings.size = min(30, max(14, store.settings.size + delta))
    }
}

/// The display's brightness, as the system's own slider sets it.
enum ScreenBrightness {
    private static var screen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.screen
    }

    static var current: Double? { screen.map { Double($0.brightness) } }

    static func set(_ value: Double) { screen?.brightness = CGFloat(min(1, max(0, value))) }
}
