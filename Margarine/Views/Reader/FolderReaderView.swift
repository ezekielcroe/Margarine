import SwiftUI
import SwiftData

enum ReaderSheet: Identifiable {
    case files, outline, annotations, settings, flavour, info
    case editAnnotation(UUID, focusNote: Bool = false)

    var id: String {
        switch self {
        case .files: "files"
        case .outline: "outline"
        case .annotations: "annotations"
        case .settings: "settings"
        case .flavour: "flavour"
        case .info: "info"
        case .editAnnotation(let id, _): "edit-\(id)"
        }
    }
}

enum PanelTab: String, CaseIterable, Identifiable {
    case files, outline, annotations
    var id: String { rawValue }
    var label: String {
        switch self {
        case .files: "Files"
        case .outline: "Contents"
        case .annotations: "Annotations"
        }
    }
}

/// The open document, after it was moved, renamed or deleted outside Margarine.
struct MissingDocument: Equatable {
    var path: String
    var title: String
    /// What to read instead: the next document in the old order that is still there.
    var replacement: String?
}

/// Reads one Library folder like a book: its Markdown files are the chapters.
struct FolderReaderView: View {
    let folder: LibraryFolder

    @Environment(\.modelContext) private var context
    @Environment(SettingsStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var session: FolderSession
    @State private var reader = ReaderController()
    @State private var chromeVisible = true
    @State private var sheet: ReaderSheet?
    @State private var panelVisible = false
    @State private var panelTab: PanelTab = .files
    @State private var expanded: ExpandedBlock?
    @State private var pendingExternal: URL?
    @State private var annotations: [Annotation] = []
    @State private var unattachedIDs: Set<UUID> = []
    @State private var docState: DocumentState?
    @State private var renderedAt = Date.distantPast
    @State private var toast: String?
    @State private var isWide = false
    @State private var findActive = false
    @State private var findQuery = ""
    @State private var showSpinner = false
    @State private var missing: MissingDocument?

    init(folder: LibraryFolder) {
        self.folder = folder
        _session = State(initialValue: FolderSession(folder: folder))
    }

    private var theme: ReaderSettings.Theme { store.settings.resolvedTheme(colorScheme) }

    /// A light or dark reading theme makes the chrome around the page match it. The app root applies
    /// it (`SettingsStore.effectiveScheme`); each sheet and cover is its own presentation, so they
    /// apply it too.
    private var readerScheme: ColorScheme? {
        store.settings.theme == .system ? nil : (store.settings.theme.isDark ? .dark : .light)
    }

    /// Slides in from an edge, or just fades with Reduce Motion on.
    private func slide(_ edge: Edge) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 700
            HStack(spacing: 0) {
                if wide && panelVisible {
                    companionPanel
                        .frame(width: geo.size.width / 2)
                        .transition(reduceMotion ? .opacity : .move(edge: .leading))
                    Divider()
                }
                readerArea
            }
            .onAppear { isWide = wide }
            .onChange(of: wide) { _, newValue in isWide = newValue }
        }
        .background(theme.background.ignoresSafeArea())
        .navigationTitle(reader.info?.title ?? session.currentPath.map(session.title(for:)) ?? folder.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .toolbar(chromeVisible ? .visible : .hidden, for: .navigationBar)
        .statusBarHidden(!chromeVisible)
        .sheet(item: $sheet) { sheetContent($0).preferredColorScheme(store.effectiveScheme) }
        .fullScreenCover(item: $expanded) { block in
            ExpandedBlockView(block: block, settings: store.settings.payload(colorScheme), folderRoot: session.rootURL, background: theme.background)
                .preferredColorScheme(store.effectiveScheme)
        }
        .confirmationDialog("Open this link in your browser?", isPresented: externalBinding, titleVisibility: .visible, presenting: pendingExternal) { url in
            Button("Open in Browser") { openURL(url) }
            Button("Copy Link") { UIPasteboard.general.url = url; showToast("Link copied") }
        } message: { url in
            Text(url.absoluteString)
        }
        .overlay(alignment: .top) { toastView }
        .task { await start() }
        .onAppear { store.activeReaderScheme = readerScheme }
        .onChange(of: store.settings.theme) { _, _ in store.activeReaderScheme = readerScheme }
        .onDisappear {
            store.activeReaderScheme = nil
            save()
            session.close()
            // Back in the Library: have a page ready for the next folder.
            ReaderPagePool.shared.prepare(after: .milliseconds(600))
        }
        .onChange(of: store.settings) { _, _ in pushSettings() }
        .onChange(of: store.documentPrefs.showTitleBlock) { _, _ in pushMetaPrefs() }
        .onChange(of: store.documentPrefs.fieldVisibility) { _, _ in pushMetaPrefs() }
        .onChange(of: store.documentPrefs.showFrontMatterTitles) { _, _ in Task { await loadTitlesIfWanted() } }
        .onChange(of: colorScheme) { _, _ in pushSettings() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: Task { await refreshFolder() }
            // Leaving the app may be the last chance: save the reading position now, not on autosave.
            case .background: save()
            default: break
            }
        }
    }

    // MARK: Layout

    private var readerArea: some View {
        ZStack(alignment: .bottom) {
            ReaderWebView(
                controller: reader,
                background: UIColor(theme.background),
                scrollEnabled: store.settings.mode == .scroll,
                immersive: true
            )
            .ignoresSafeArea()

            if session.isLoading {
                // Most folders open in well under a second: no spinner unless it is actually slow.
                if showSpinner { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            } else if let message = session.errorMessage {
                ContentUnavailableView {
                    Label("Can’t open this folder", systemImage: "folder.badge.questionmark")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try again", systemImage: "arrow.clockwise") { Task { await start() } }
                        .buttonStyle(.bordered)
                }
                .background(theme.background)
            } else if let missing {
                missingView(missing)
            }

            if findActive && !reader.selectionActive {
                FindBar(
                    query: $findQuery,
                    count: reader.findCount,
                    index: reader.findIndex,
                    hasMore: reader.findHasMore
                ) { direction in
                    reader.call("findStep", direction)
                } onDone: {
                    closeFind()
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .transition(slide(.bottom))
                // Search as the reader types, once they pause.
                .task(id: findQuery) {
                    try? await Task.sleep(for: .milliseconds(180))
                    guard !Task.isCancelled else { return }
                    reader.call("find", findQuery)
                }
            } else if reader.selectionActive {
                HighlightBar { color in
                    Task { await addHighlight(color: color, editNote: false) }
                } onNote: {
                    Task { await addHighlight(color: .yellow, editNote: true) }
                }
                .padding(.bottom, 20)
                .transition(slide(.bottom))
            } else if chromeVisible && missing == nil {
                bottomBar
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .transition(slide(.bottom))
            } else if reader.isPaged && reader.pageCount > 1 && missing == nil {
                Text("\(reader.page + 1) / \(reader.pageCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.foreground.opacity(0.45))
                    .padding(.bottom, 6)
                    // Centre under the full-width text, not the safe area (the Duo cover keeps a side
                    // inset for its camera even with the status bar hidden).
                    .frame(maxWidth: .infinity)
                    .ignoresSafeArea(.container, edges: .horizontal)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: chromeVisible)
        .animation(.easeOut(duration: 0.2), value: reader.selectionActive)
        .animation(.easeOut(duration: 0.2), value: findActive)
        .task(id: session.isLoading) {
            showSpinner = false
            guard session.isLoading else { return }
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { showSpinner = session.isLoading }
        }
        .background { keyboardPaging }
    }

    private func missingView(_ missing: MissingDocument) -> some View {
        ContentUnavailableView {
            Label("“\(missing.title)” was moved or deleted", systemImage: "doc.questionmark")
        } description: {
            Text("It’s no longer in “\(folder.name)”. Your highlights in it are kept, in case it comes back.")
        } actions: {
            if let next = missing.replacement {
                Button("Open “\(session.title(for: next))”") { Task { await open(next) } }
                    .buttonStyle(.borderedProminent)
            }
            Button("Choose a File", systemImage: "folder") { show(.files) }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background)
    }

    /// Arrow keys, Space (Shift-Space back) and Page Up/Down turn pages on a hardware keyboard. These
    /// catch the keys while the page isn't focused; once it is, reader.js handles the same keys.
    private var keyboardPaging: some View {
        let enabled = sheet == nil && !findActive && missing == nil && session.currentPath != nil && expanded == nil
        return ZStack {
            ForEach(Array(Self.pageKeys.enumerated()), id: \.offset) { _, key in
                Button(key.forward ? "Next page" : "Previous page") { reader.call("turnPage", key.forward ? 1 : -1) }
                    .keyboardShortcut(key.key, modifiers: key.modifiers)
            }
        }
        .disabled(!enabled)
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static let pageKeys: [(key: KeyEquivalent, modifiers: EventModifiers, forward: Bool)] = [
        (.rightArrow, [], true), (.downArrow, [], true), (.pageDown, [], true), (.space, [], true),
        (.leftArrow, [], false), (.upArrow, [], false), (.pageUp, [], false), (.space, .shift, false),
    ]

    private var bottomBar: some View {
        HStack(spacing: 4) {
            Button { goToAdjacent(next: false) } label: {
                Image(systemName: "chevron.left").frame(width: 44, height: 44)
            }
            .disabled(previousPath == nil)
            .keyboardShortcut("[", modifiers: .command)
            .accessibilityLabel("Previous document")

            if !session.backStack.isEmpty {
                Button { goBack() } label: {
                    Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Back to where you were")
            }

            Spacer(minLength: 4)

            Text(progressLabel)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button { goToAdjacent(next: true) } label: {
                Image(systemName: "chevron.right").frame(width: 44, height: 44)
            }
            .disabled(nextPath == nil)
            .keyboardShortcut("]", modifiers: .command)
            .accessibilityLabel("Next document")
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .glassEffect(.regular, in: .capsule)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { Task { await toggleBookmark() } } label: {
                Image(systemName: reader.visibleBookmarks.isEmpty ? "bookmark" : "bookmark.fill")
            }
            .disabled(session.currentPath == nil || missing != nil)
            .keyboardShortcut("d", modifiers: .command)
            .accessibilityLabel(reader.visibleBookmarks.isEmpty ? "Bookmark this page" : "Remove bookmark")
            .help(reader.visibleBookmarks.isEmpty ? "Bookmark this page" : "Remove bookmark")
            Button { openFind() } label: { Image(systemName: "magnifyingglass") }
                .disabled(session.currentPath == nil || missing != nil)
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityLabel("Find in page")
                .help("Find in page")
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { show(.files) } label: { Image(systemName: "folder") }
                .accessibilityLabel("Files in this folder")
                .help("Files in this folder")
            Button { show(.outline) } label: { Image(systemName: "list.bullet") }
                .accessibilityLabel("Contents")
                .help("Contents")
            Button { show(.annotations) } label: { Image(systemName: "highlighter") }
                .accessibilityLabel("Bookmarks and highlights")
                .help("Bookmarks and highlights")
            Button { openFormat() } label: { Image(systemName: "textformat.size") }
                .accessibilityLabel("Format text")
                .help("Format text")
        }
    }

    private var companionPanel: some View {
        VStack(spacing: 0) {
            Picker("Panel", selection: $panelTab) {
                ForEach(PanelTab.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(12)
            if panelTab == .annotations {
                HStack {
                    Spacer()
                    exportMenu
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 4)
            }
            panelContent(panelTab, dismissOnSelect: false)
        }
        .background(Color(.systemGroupedBackground))
    }

    @ViewBuilder
    private func panelContent(_ tab: PanelTab, dismissOnSelect: Bool) -> some View {
        switch tab {
        case .files:
            NavigatorList(
                nodes: session.tree?.nodes ?? [],
                documents: session.documents,
                currentPath: session.currentPath,
                states: documentStates(),
                subtitles: store.documentPrefs.showFrontMatterTitles ? session.frontMatterTitles : [:]
            ) { path in
                if dismissOnSelect { sheet = nil }
                Task { await open(path) }
            }
        case .outline:
            OutlineList(headings: reader.info?.headings ?? [],
                        onInfo: reader.info?.meta == nil ? nil : { sheet = .info }) { heading in
                if dismissOnSelect { sheet = nil }
                reader.call("goToLine", heading.line)
            }
        case .annotations:
            AnnotationsList(annotations: annotations, unattached: unattachedIDs,
                            onBookmarkPage: session.currentPath == nil ? nil : {
                                if dismissOnSelect { sheet = nil }
                                Task { await toggleBookmark() }
                            }) { annotation in
                if dismissOnSelect { sheet = nil }
                reader.call("goToAnnotation", annotation.id.uuidString)
            } onEdit: { annotation in
                sheet = .editAnnotation(annotation.id)
            } onRename: { annotation, label in
                annotation.note = label
                annotation.modifiedAt = .now
                save()
                reloadAnnotations()
            } onDelete: { annotation in
                delete(annotation)
            }
        }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: ReaderSheet) -> some View {
        switch sheet {
        case .files:
            NavigationStack {
                panelContent(.files, dismissOnSelect: true)
                    .navigationTitle(folder.name)
                    .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.medium, .large])
        case .outline:
            NavigationStack {
                panelContent(.outline, dismissOnSelect: true)
                    .navigationTitle("Contents")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.medium, .large])
        case .annotations:
            NavigationStack {
                panelContent(.annotations, dismissOnSelect: true)
                    .navigationTitle("Bookmarks and highlights")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) { exportMenu }
                    }
            }
            .presentationDetents([.medium, .large])
        case .settings:
            // Short, and the page behind is neither dimmed nor blocked, so every change is seen live.
            FormatPanel(flavour: reader.info.map(flavourLabel)) { self.sheet = .flavour }
                .presentationDetents([.height(FormatPanel.compactHeight), .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .height(FormatPanel.compactHeight)))
                .presentationContentInteraction(.scrolls)
        case .flavour:
            if let info = reader.info {
                FlavourSheet(
                    info: info,
                    documentChoice: docState?.flavourOverride ?? "auto",
                    folderChoice: folder.flavourOverride ?? "auto",
                    repairsEnabled: docState?.repairsEnabled ?? true
                ) { document, folderChoice, repairs in
                    applyFlavour(document: document, folder: folderChoice, repairs: repairs)
                } onGoToLine: { line in
                    self.sheet = nil
                    reader.call("goToLine", line)
                }
                .presentationDetents([.medium, .large])
            }
        case .info:
            DocumentInfoSheet(meta: reader.info?.meta)
                .presentationDetents([.medium, .large])
        case .editAnnotation(let id, let focusNote):
            if let annotation = annotation(with: id) {
                AnnotationEditor(annotation: annotation, focusNote: focusNote) {
                    // Runs when the editor closes, including after Delete.
                    guard annotation.modelContext != nil, !annotation.isDeleted else { return }
                    // A note that is only spaces or blank lines is no note.
                    let trimmed = annotation.note.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed != annotation.note { annotation.note = trimmed }
                    annotation.modifiedAt = .now
                    save()
                    reloadAnnotations()
                } onDelete: {
                    self.sheet = nil
                    delete(annotation)
                }
                .presentationDetents([.medium, .large])
            } else {
                ContentUnavailableView("This mark was deleted", systemImage: "highlighter",
                                       description: Text("Close this and pick another from Bookmarks and highlights."))
                    .presentationDetents([.medium])
            }
        }
    }

    @ViewBuilder
    private var toastView: some View {
        if let toast {
            Text(toast)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .rect(cornerRadius: 20))
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .accessibilityAddTraits(.isStaticText)
                .transition(slide(.top))
        }
    }

    // MARK: Derived

    private var nextPath: String? { session.currentPath.flatMap(session.next(after:)) }
    private var previousPath: String? { session.currentPath.flatMap(session.previous(before:)) }

    private var progressLabel: String {
        guard session.currentPath != nil else { return "" }
        if reader.isPaged { return "Page \(reader.page + 1) of \(reader.pageCount)" }
        return "\(Int((reader.progress * 100).rounded()))%"
    }

    private func flavourLabel(_ info: RenderInfo) -> String {
        let short = ["gfm": "GFM", "obsidian": "Obsidian", "chat": "Chat", "commonmark": "CommonMark"][info.flavour] ?? info.flavour
        let fixes = info.repairs.count
        return fixes == 0 ? short : "\(short) · \(fixes) fix\(fixes == 1 ? "" : "es")"
    }

    private var externalBinding: Binding<Bool> {
        Binding(get: { pendingExternal != nil }, set: { if !$0 { pendingExternal = nil } })
    }

    // MARK: Flow

    private func start() async {
        reader.onEvent = { event in handle(event) }
        pushSettings()
        pushMetaPrefs()
        await session.open()
        reader.schemeHandler.folderRoot = session.rootURL
        guard let tree = session.tree else { return }
        reader.call("setFolder", FolderPayload(files: tree.allPaths, signals: .init(obsidian: tree.hasObsidian)))
        if let path = session.initialPath { await open(path) }
        await loadTitlesIfWanted()
    }

    private func loadTitlesIfWanted() async {
        guard store.documentPrefs.showFrontMatterTitles, session.tree != nil else { return }
        await session.loadFrontMatterTitles()
    }

    private func refreshFolder() async {
        guard session.tree != nil else { return }
        let before = session.documents
        await session.refresh()
        if let tree = session.tree {
            reader.call("setFolder", FolderPayload(files: tree.allPaths, signals: .init(obsidian: tree.hasObsidian)))
        }
        noticeIfCurrentMissing(previousOrder: before)
        await loadTitlesIfWanted()
    }

    /// The open file may have been moved, renamed or deleted while Margarine was in the background.
    private func noticeIfCurrentMissing(previousOrder: [String]) {
        guard let current = session.currentPath, !session.contains(current) else {
            missing = nil
            return
        }
        let replacement = FolderScanner.replacement(for: current, previousOrder: previousOrder, remaining: session.documents)
        sheet = nil
        closeFind()
        chromeVisible = true
        missing = MissingDocument(path: current, title: reader.info?.title ?? session.title(for: current), replacement: replacement)
    }

    // MARK: Export

    private var exportMenu: some View {
        ExportMenu(hasDocumentAnnotations: !annotations.isEmpty) { scope, format in
            Task { await export(scope, as: format) }
        }
    }

    private func export(_ scope: AnnotationExport.Scope, as format: ExportFormat) async {
        guard let snapshot = await AnnotationExporter.snapshot(
            scope: scope, folder: folder, currentPath: session.currentPath, session: session, context: context
        ) else {
            showToast(scope == .folder ? "Nothing to export yet. Highlight or bookmark something first."
                                       : "Nothing to export in this document yet")
            return
        }
        do {
            AnnotationExporter.share(try AnnotationExporter.write(snapshot, as: format))
        } catch {
            showToast("Couldn’t create the export file. Try again.")
        }
    }

    // MARK: Bookmarks and find

    /// Kindle-style: adds a bookmark at the reading position, or removes the one(s) on this page.
    private func toggleBookmark() async {
        guard let path = session.currentPath else { return }
        let visible = reader.visibleBookmarks
        if !visible.isEmpty {
            for id in visible {
                if let bookmark = annotation(with: id) { context.delete(bookmark) }
            }
            save()
            reloadAnnotations()
            showToast("Bookmark removed")
            return
        }
        guard let anchor = await reader.captureBookmark() else {
            showToast("No text on this page to bookmark")
            return
        }
        let bookmark = Annotation(folderID: folder.id, path: path, color: HighlightColor.yellow.rawValue, anchor: anchor)
        bookmark.kind = "bookmark"
        context.insert(bookmark)
        save()
        reloadAnnotations()
        showToast("Page bookmarked")
    }

    private func openFormat() {
        chromeVisible = false // clear the view onto the page
        sheet = .settings
    }

    private func openFind() {
        sheet = nil
        findActive = true
        if !findQuery.isEmpty { reader.call("find", findQuery) }
    }

    private func closeFind() {
        findActive = false
        findQuery = ""
        reader.call("clearFind")
    }

    private func pushMetaPrefs() {
        reader.call("setMetaPrefs", store.documentPrefs.payload)
    }

    private func pushSettings() {
        reader.call("applySettings", store.settings.payload(colorScheme))
    }

    private func show(_ sheetKind: ReaderSheet) {
        let tab: PanelTab? = switch sheetKind {
        case .files: .files
        case .outline: .outline
        case .annotations: .annotations
        default: nil
        }
        if isWide, let tab {
            withAnimation(.easeOut(duration: 0.3)) {
                if panelVisible && panelTab == tab { panelVisible = false } else { panelTab = tab; panelVisible = true }
            }
        } else {
            sheet = sheetKind
        }
    }

    private func open(_ path: String, position: ReaderPosition? = nil, atEnd: Bool = false,
                      fragment: String? = nil, fromStart: Bool = false, pushBack: Bool = false) async {
        if pushBack, let current = session.currentPath {
            session.backStack.append(BackEntry(path: current, position: reader.lastPosition))
        }
        do {
            let text = try await session.read(path)
            let state = documentState(for: path)
            state.lastOpenedAt = .now
            if folder.lastDocumentPath != path { folder.lastDocumentTitle = nil }
            folder.lastDocumentPath = path
            folder.lastOpenedAt = .now
            docState = state
            // Controls show when the folder opens; moving to another document starts reading.
            if let previous = session.currentPath, previous != path { chromeVisible = false }
            session.currentPath = path
            missing = nil
            annotations = fetchAnnotations(for: path)
            unattachedIDs = []
            let restore: ReaderPosition? = (fromStart || atEnd || fragment != nil) ? nil : (position ?? state.position)
            renderedAt = .now
            reader.call("render", RenderPayload(
                path: path,
                markdown: text,
                flavour: state.flavourOverride ?? folder.flavourOverride ?? "auto",
                repairs: state.repairsEnabled,
                position: restore,
                atEnd: atEnd,
                fragment: fragment,
                annotations: annotations.map(\.dto),
                next: session.next(after: path).map { .init(title: session.title(for: $0)) }
            ))
            save()
        } catch {
            showToast("Couldn’t open “\(session.title(for: path))”. Make sure it’s downloaded, then try again.")
        }
    }

    private func handle(_ event: ReaderEvent) {
        switch event {
        case .rendered(let info):
            if folder.lastDocumentPath == session.currentPath, folder.lastDocumentTitle != info.title {
                folder.lastDocumentTitle = info.title // for the Library's "Continue:" line
            }
            // Controls stay put until the reader turns a page, scrolls or taps: nothing
            // disappears on a timer from under a finger that is reaching for it.
            unattachedIDs = Set(info.unattached.compactMap(UUID.init(uuidString:)))
            // Keep searching for the same words in the next document.
            if findActive, !findQuery.isEmpty { reader.call("find", findQuery) }
        case .position(let position, let progress, let byUser):
            if let docState {
                docState.line = position.line
                docState.frac = position.frac
                docState.progress = progress
                if progress >= 0.98 { docState.finished = true }
            }
            // Reading on (scrolling, turning a page) puts the controls away.
            if byUser, chromeVisible, sheet == nil, Date.now.timeIntervalSince(renderedAt) > 1.0 {
                chromeVisible = false
            }
        case .tap:
            chromeVisible.toggle()
        case .metaTapped:
            sheet = .info
        case .edge(let next):
            goToAdjacent(next: next)
        case .open(let path, let fragment):
            if path == session.currentPath {
                session.backStack.append(BackEntry(path: path, position: reader.lastPosition))
                if let fragment { reader.call("goToFragment", fragment) }
            } else if session.contains(path) {
                Task { await open(path, fragment: fragment, pushBack: true) }
            }
        case .external(let url):
            pendingExternal = url
        case .annotationTapped(let id):
            sheet = .editAnnotation(id)
        case .annotationsPainted(let ids):
            unattachedIDs = Set(ids)
        case .expand(let block):
            expanded = block
        case .copy(let text):
            UIPasteboard.general.string = text
            showToast("Copied")
        case .missingLink(let href):
            showToast("“\(href)” isn’t in this folder")
        case .menuHighlight(let withNote):
            Task { await addHighlight(color: .yellow, editNote: withNote) }
        case .contentProcessRestarted:
            if let path = session.currentPath {
                pushSettings()
                pushMetaPrefs()
                if let tree = session.tree {
                    reader.call("setFolder", FolderPayload(files: tree.allPaths, signals: .init(obsidian: tree.hasObsidian)))
                }
                Task { await open(path, position: reader.lastPosition) }
            }
        }
    }

    private func goToAdjacent(next: Bool) {
        guard let current = session.currentPath else { return }
        if next, let path = session.next(after: current) {
            Task { await open(path, fromStart: true) }
        } else if !next, let path = session.previous(before: current) {
            Task { await open(path, atEnd: true) }
        }
    }

    private func goBack() {
        guard let entry = session.backStack.popLast() else { return }
        if entry.path == session.currentPath, let position = entry.position {
            reader.call("goToPosition", position)
        } else {
            Task { await open(entry.path, position: entry.position) }
        }
    }

    // MARK: Annotations

    private func addHighlight(color: HighlightColor, editNote: Bool) async {
        guard let path = session.currentPath, let anchor = await reader.captureSelection() else { return }
        let annotation = Annotation(folderID: folder.id, path: path, color: color.rawValue, anchor: anchor)
        context.insert(annotation)
        save()
        reloadAnnotations()
        reader.call("clearSelection")
        if editNote { sheet = .editAnnotation(annotation.id, focusNote: true) }
    }

    private func delete(_ annotation: Annotation) {
        context.delete(annotation)
        save()
        reloadAnnotations()
    }

    /// The store is the single source of truth: re-read it after every change rather than
    /// patching the in-memory list, so the page, the list and the editor never disagree.
    private func reloadAnnotations() {
        guard let path = session.currentPath else { return }
        annotations = fetchAnnotations(for: path)
        reader.call("setAnnotations", annotations.map(\.dto))
    }

    private func annotation(with id: UUID) -> Annotation? {
        if let match = annotations.first(where: { $0.id == id }) { return match }
        let descriptor = FetchDescriptor<Annotation>(predicate: #Predicate { $0.id == id })
        return try? context.fetch(descriptor).first
    }

    // MARK: Flavour

    private func applyFlavour(document: String, folder folderChoice: String, repairs: Bool) {
        guard let path = session.currentPath else { return }
        let state = documentState(for: path)
        let unchanged = (state.flavourOverride ?? "auto") == document && (folder.flavourOverride ?? "auto") == folderChoice
            && state.repairsEnabled == repairs
        guard !unchanged else { return } // Done without changes: no need to redraw the page
        state.flavourOverride = document == "auto" ? nil : document
        state.repairsEnabled = repairs
        folder.flavourOverride = folderChoice == "auto" ? nil : folderChoice
        save()
        Task { await open(path, position: reader.lastPosition) }
    }

    // MARK: Persistence

    private func documentState(for path: String) -> DocumentState {
        let key = DocumentState.key(folderID: folder.id, path: path)
        let descriptor = FetchDescriptor<DocumentState>(predicate: #Predicate { $0.key == key })
        if let existing = try? context.fetch(descriptor).first { return existing }
        let state = DocumentState(folderID: folder.id, path: path)
        context.insert(state)
        return state
    }

    private func documentStates() -> [String: DocumentState] {
        let folderID = folder.id
        let descriptor = FetchDescriptor<DocumentState>(predicate: #Predicate { $0.folderID == folderID })
        let states = (try? context.fetch(descriptor)) ?? []
        return Dictionary(states.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func fetchAnnotations(for path: String) -> [Annotation] {
        let folderID = folder.id
        let descriptor = FetchDescriptor<Annotation>(
            predicate: #Predicate { $0.folderID == folderID && $0.path == path },
            sortBy: [SortDescriptor(\.line), SortDescriptor(\.createdAt)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Saves the store. If that fails the reader is told: the change stays pending and SwiftData
    /// tries again with the next save, but nobody should believe a highlight is safe when it isn't.
    private func save() {
        do {
            try context.save()
        } catch {
            print("[store] save failed: \(error)")
            showToast("Couldn’t save your latest change. Margarine will try again with the next one.")
        }
    }

    private func showToast(_ message: String) {
        withAnimation(.easeOut(duration: 0.2)) { toast = message }
        AccessibilityNotification.Announcement(message).post()
        // Long enough to read: longer messages stay up longer.
        let seconds = 1.8 + Double(max(0, message.count - 24)) * 0.05
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            withAnimation(.easeOut(duration: 0.2)) { if toast == message { toast = nil } }
        }
    }
}
