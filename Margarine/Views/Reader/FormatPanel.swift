import SwiftUI
import UniformTypeIdentifiers

// MARK: - Reading settings

/// The five reading themes as swatches, each showing its own text colour.
struct ThemePicker: View {
    @Binding var theme: ReaderSettings.Theme
    var font: SwiftUI.Font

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
                                    .font(font)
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

/// The ready-made styles as small pages, each set in its own font on its own paper.
struct StylePicker: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        HStack(spacing: 8) {
            ForEach(ReadingStyle.all) { style in
                StyleCard(style: style, selected: store.settings.style == style) {
                    store.settings.apply(style)
                }
            }
        }
        .sensoryFeedback(.selection, trigger: store.settings.style?.id)
    }
}

private struct StyleCard: View {
    let style: ReadingStyle
    let selected: Bool
    let action: () -> Void

    /// Original follows the system, so its page is half light and half dark, as Auto's swatch is.
    private var paper: AnyShapeStyle {
        style.theme == .system
            ? AnyShapeStyle(LinearGradient(colors: [ReaderSettings.Theme.light.background, ReaderSettings.Theme.dark.background],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
            : AnyShapeStyle(style.theme.background)
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(paper)
                    .frame(height: 52)
                    .overlay {
                        Text("Aa")
                            .font(style.font.preview(size: 20))
                            .foregroundStyle(style.theme == .system ? Color.primary : style.theme.foreground)
                    }
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: selected ? 2.5 : 1))
                Text(style.label)
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(style.label) style")
        .accessibilityHint("Sets the colours, font and spacing")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Every reading option, as a form. Used from Settings.
struct ReadingOptionsForm: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Style") {
                StylePicker().padding(.vertical, 4)
            }
            Section("Colours") {
                ThemePicker(theme: $store.settings.theme, font: store.settings.previewFont(size: 15, weight: .medium))
                    .padding(.vertical, 4)
            }
            Section {
                NavigationLink {
                    FontsView()
                } label: {
                    LabeledContent("Font", value: store.settings.fontLabel)
                }
                Toggle("Use system text size", isOn: $store.settings.followSystemSize)
                if !store.settings.followSystemSize {
                    Stepper(value: $store.settings.size, in: 14...30, step: 1) {
                        LabeledContent("Size", value: "\(Int(store.settings.size)) pt")
                    }
                }
            } header: {
                Text("Text")
            } footer: {
                Text(store.settings.followSystemSize
                     ? "Text follows Larger Text in the iPhone’s Accessibility settings."
                     : "Turn on to follow Larger Text in the iPhone’s Accessibility settings.")
            }
            ReadingLayoutRows()
        }
    }
}

/// Spacing, measure and layout: shared by the Format panel and Settings.
private struct ReadingLayoutRows: View {
    /// What fits on the open page; nil in Settings, where no page is open.
    var lineFit: LineFit?

    @Environment(SettingsStore.self) private var store

    /// The line length is a most: on a page narrower than that, lines fill the page and the slider has
    /// no effect above what fits. Says so, so a slider that seems to do nothing isn't a mystery.
    private var screenLimit: String? {
        guard let lineFit, lineFit.characters < Int(store.settings.measure) else { return nil }
        let fits = "about \(lineFit.characters) characters"
        return lineFit.columns > 1
            ? "Each page here fits \(fits) a line. Turn off two pages, or use smaller text, for longer lines."
            : "This screen fits \(fits) a line at this size."
    }

    var body: some View {
        @Bindable var store = store
        Section("Layout") {
            Picker("Reading mode", selection: $store.settings.mode) {
                ForEach(ReaderSettings.Mode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if store.settings.mode == .paged {
                Picker("Page turn", selection: $store.settings.pageTurn) {
                    ForEach(ReaderSettings.PageTurn.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Two pages on wide screens", isOn: $store.settings.spread)
                Toggle("End page after each document", isOn: $store.settings.endPages)
            }
            VStack(alignment: .leading) {
                LabeledContent("Line spacing", value: String(format: "%.2f", store.settings.lineHeight))
                Slider(value: $store.settings.lineHeight, in: 1.2...2.0, step: 0.05)
                    .accessibilityLabel("Line spacing")
            }
            VStack(alignment: .leading) {
                LabeledContent("Line length", value: "\(Int(store.settings.measure)) characters")
                Slider(value: $store.settings.measure, in: 30...100, step: 2)
                    .accessibilityLabel("Line length")
                    .accessibilityHint(screenLimit ?? "")
                if let screenLimit {
                    Text(screenLimit)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Justify text", isOn: $store.settings.justify)
                if store.settings.justify, lineFit?.ragged == true {
                    Text("Lines on this page are too short to justify well, so they’re left ragged. Justified text returns on wider pages or with smaller text.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Picker("Paragraphs", selection: $store.settings.indents) {
                Text("Spaced").tag(false)
                Text("Indented").tag(true)
            }
            Toggle("Paragraph numbers", isOn: $store.settings.paragraphNumbers)
        }
        .animation(.default, value: screenLimit)
        .animation(.default, value: lineFit?.ragged)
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
    /// What fits on the open page, for the line length row.
    var lineFit: LineFit?
    var onFlavour: () -> Void = {}

    @Environment(SettingsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var brightness: Double = 0.5
    @State private var showFonts = false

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
                            .disabled(store.settings.followSystemSize || store.settings.size <= 14)
                            .accessibilityLabel("Smaller text")
                            Text(store.settings.followSystemSize ? "Auto" : "\(Int(store.settings.size))")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 28)
                                .accessibilityHidden(true)
                            Button { step(1) } label: {
                                Image(systemName: "textformat.size.larger")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .disabled(store.settings.followSystemSize || store.settings.size >= 30)
                            .accessibilityLabel("Larger text")
                        }
                        .buttonStyle(.borderless)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                        .accessibilityElement(children: .contain)
                        .accessibilityValue(store.settings.followSystemSize ? "Follows system text size" : "\(Int(store.settings.size)) points")

                        Button { showFonts = true } label: {
                            Text(store.settings.fontLabel)
                                .font(store.settings.previewFont(size: 17))
                                .lineLimit(1)
                                .foregroundStyle(Color.primary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Font: \(store.settings.fontLabel)")
                    }

                    StylePicker().padding(.vertical, 2)
                }
                .listRowSeparator(.hidden)

                Section("Colours") {
                    ThemePicker(theme: $store.settings.theme, font: store.settings.previewFont(size: 15, weight: .medium))
                        .padding(.vertical, 4)
                }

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

                ReadingLayoutRows(lineFit: lineFit)
            }
            .contentMargins(.top, 0, for: .scrollContent)
            .navigationDestination(isPresented: $showFonts) { FontsView() }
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

// MARK: - Fonts

extension ReaderSettings {
    /// The font in use: an added one while it is installed, else the chosen built-in.
    var userFont: FontLibrary.Family? { FontLibrary.shared.family(id: userFontID) }

    var fontLabel: String { userFont?.name ?? font.label }

    func previewFont(size: CGFloat, weight: SwiftUI.Font.Weight = .regular) -> SwiftUI.Font {
        if let userFont { return .custom(userFont.previewName, fixedSize: size).weight(weight) }
        return font.preview(size: size, weight: weight)
    }
}

/// Every font, each shown in itself, plus the reader's own: add from Files, swipe to remove.
struct FontsView: View {
    @Environment(SettingsStore.self) private var store
    @State private var importing = false
    @State private var failure: String?
    private var library: FontLibrary { FontLibrary.shared }

    var body: some View {
        List {
            Section("Built in") {
                ForEach(ReaderSettings.Font.allCases) { font in
                    row(font.label, font: font.preview(size: 19), selected: store.settings.userFont == nil && store.settings.font == font) {
                        store.settings.userFontID = nil
                        store.settings.font = font
                    }
                }
            }
            Section {
                ForEach(library.families) { family in
                    row(family.name, font: .custom(family.previewName, fixedSize: 19),
                        detail: family.faces.count == 1 ? "1 style" : "\(family.faces.count) styles",
                        selected: store.settings.userFontID == family.id) {
                        store.settings.userFontID = family.id
                    }
                    .swipeActions {
                        Button("Remove", systemImage: "trash", role: .destructive) { remove(family) }
                    }
                }
                Button("Add Fonts…", systemImage: "plus") { importing = true }
            } header: {
                Text("Your fonts")
            } footer: {
                Text("Add .ttf or .otf files from Files, such as OpenDyslexic, Atkinson Hyperlegible or a font you bought. Add a family’s bold and italic files too, so emphasis looks right.")
            }
        }
        .navigationTitle("Font")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.font], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            do {
                let added = try library.add(urls)
                if let first = added.first { store.settings.userFontID = first.id }
            } catch {
                failure = error.localizedDescription
            }
        }
        .alert("Couldn’t add the font", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func row(_ name: String, font: SwiftUI.Font, detail: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(font).foregroundStyle(Color.primary)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor).fontWeight(.semibold) }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func remove(_ family: FontLibrary.Family) {
        if store.settings.userFontID == family.id { store.settings.userFontID = nil }
        library.remove(family)
    }
}
