import SwiftUI
import SwiftData

enum ReaderSheet: Identifiable {
    case files, outline, annotations, settings, flavour
    case editAnnotation(UUID, focusNote: Bool = false)

    var id: String {
        switch self {
        case .files: "files"
        case .outline: "outline"
        case .annotations: "annotations"
        case .settings: "settings"
        case .flavour: "flavour"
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

/// Reads one Library folder like a book: its Markdown files are the chapters.
struct FolderReaderView: View {
    let folder: LibraryFolder

    @Environment(\.modelContext) private var context
    @Environment(SettingsStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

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

    init(folder: LibraryFolder) {
        self.folder = folder
        _session = State(initialValue: FolderSession(folder: folder))
    }

    private var theme: ReaderSettings.Theme { store.settings.resolvedTheme(colorScheme) }

    /// A light or dark reading theme forces the matching system appearance. Each sheet and cover is its
    /// own presentation, so they need this too or they stay in the system appearance.
    private var forcedScheme: ColorScheme? {
        store.settings.theme == .system ? nil : (theme.isDark ? .dark : .light)
    }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 700
            HStack(spacing: 0) {
                if wide && panelVisible {
                    companionPanel
                        .frame(width: geo.size.width / 2)
                        .transition(.move(edge: .leading))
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
        .preferredColorScheme(forcedScheme)
        .statusBarHidden(!chromeVisible)
        .sheet(item: $sheet) { sheetContent($0).preferredColorScheme(forcedScheme) }
        .fullScreenCover(item: $expanded) { block in
            ExpandedBlockView(block: block, settings: store.settings.payload(colorScheme), folderRoot: session.rootURL, background: theme.background)
                .preferredColorScheme(forcedScheme)
        }
        .confirmationDialog("Open this link in your browser?", isPresented: externalBinding, titleVisibility: .visible, presenting: pendingExternal) { url in
            Button("Open in Browser") { openURL(url) }
            Button("Copy Link") { UIPasteboard.general.url = url; showToast("Link copied") }
        } message: { url in
            Text(url.absoluteString)
        }
        .overlay(alignment: .top) { toastView }
        .task { await start() }
        .onDisappear { session.close() }
        .onChange(of: store.settings) { _, _ in pushSettings() }
        .onChange(of: colorScheme) { _, _ in pushSettings() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshFolder() } }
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
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let message = session.errorMessage {
                ContentUnavailableView("Can’t Open Folder", systemImage: "folder.badge.questionmark", description: Text(message))
                    .background(theme.background)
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
                .transition(.move(edge: .bottom).combined(with: .opacity))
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
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if chromeVisible {
                bottomBar
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if reader.isPaged && reader.pageCount > 1 {
                Text("\(reader.page + 1) / \(reader.pageCount)")
                    .font(.caption2.monospacedDigit())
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
    }

    private var bottomBar: some View {
        HStack(spacing: 4) {
            Button { goToAdjacent(next: false) } label: {
                Image(systemName: "chevron.left").frame(width: 36, height: 36)
            }
            .disabled(previousPath == nil)
            .accessibilityLabel("Previous document")

            if !session.backStack.isEmpty {
                Button { goBack() } label: {
                    Image(systemName: "arrow.uturn.backward").frame(width: 36, height: 36)
                }
                .accessibilityLabel("Back to where you were")
            }

            Spacer(minLength: 4)

            Text(progressLabel)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if let info = reader.info {
                Button { sheet = .flavour } label: {
                    Text(flavourLabel(info))
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.quaternary, in: Capsule())
                        .fixedSize()
                }
                .layoutPriority(1)
                .accessibilityLabel("Markdown flavour: \(flavourLabel(info))")
            }

            Button { goToAdjacent(next: true) } label: {
                Image(systemName: "chevron.right").frame(width: 36, height: 36)
            }
            .disabled(nextPath == nil)
            .accessibilityLabel("Next document")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .glassEffect(.regular, in: .capsule)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { Task { await toggleBookmark() } } label: {
                Image(systemName: reader.visibleBookmarks.isEmpty ? "bookmark" : "bookmark.fill")
            }
            .disabled(session.currentPath == nil)
            .accessibilityLabel(reader.visibleBookmarks.isEmpty ? "Add bookmark" : "Remove bookmark")
            Button { openFind() } label: { Image(systemName: "magnifyingglass") }
                .disabled(session.currentPath == nil)
                .accessibilityLabel("Find in page")
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { show(.files) } label: { Image(systemName: "folder") }
                .accessibilityLabel("Files in this folder")
            Button { show(.outline) } label: { Image(systemName: "list.bullet") }
                .accessibilityLabel("Contents")
            Button { show(.annotations) } label: { Image(systemName: "highlighter") }
                .accessibilityLabel("Bookmarks and highlights")
            Button { sheet = .settings } label: { Image(systemName: "textformat.size") }
                .accessibilityLabel("Reading settings")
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
                states: documentStates()
            ) { path in
                if dismissOnSelect { sheet = nil }
                Task { await open(path) }
            }
        case .outline:
            OutlineList(headings: reader.info?.headings ?? []) { heading in
                if dismissOnSelect { sheet = nil }
                reader.call("goToLine", heading.line)
            }
        case .annotations:
            AnnotationsList(annotations: annotations, unattached: unattachedIDs) { annotation in
                if dismissOnSelect { sheet = nil }
                reader.call("goToAnnotation", annotation.id.uuidString)
            } onEdit: { annotation in
                sheet = .editAnnotation(annotation.id)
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
                    .navigationTitle("Annotations")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) { exportMenu }
                    }
            }
            .presentationDetents([.medium, .large])
        case .settings:
            ReaderSettingsSheet()
                .presentationDetents([.medium, .large])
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
        case .editAnnotation(let id, let focusNote):
            if let annotation = annotation(with: id) {
                AnnotationEditor(annotation: annotation, focusNote: focusNote) {
                    // Runs when the editor closes, including after Delete.
                    guard annotation.modelContext != nil, !annotation.isDeleted else { return }
                    // A note that is only spaces or blank lines is no note.
                    let trimmed = annotation.note.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed != annotation.note { annotation.note = trimmed }
                    annotation.modifiedAt = .now
                    try? context.save()
                    reloadAnnotations()
                } onDelete: {
                    self.sheet = nil
                    delete(annotation)
                }
                .presentationDetents([.medium, .large])
            } else {
                ContentUnavailableView("Highlight Not Found", systemImage: "highlighter",
                                       description: Text("It may have been deleted."))
                    .presentationDetents([.medium])
            }
        }
    }

    @ViewBuilder
    private var toastView: some View {
        if let toast {
            Text(toast)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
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
        await session.open()
        reader.schemeHandler.folderRoot = session.rootURL
        guard let tree = session.tree else { return }
        reader.call("setFolder", FolderPayload(files: tree.allPaths, signals: .init(obsidian: tree.hasObsidian)))
        if let path = session.initialPath { await open(path) }
    }

    private func refreshFolder() async {
        guard session.tree != nil else { return }
        await session.refresh()
        if let tree = session.tree {
            reader.call("setFolder", FolderPayload(files: tree.allPaths, signals: .init(obsidian: tree.hasObsidian)))
        }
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
            showToast(scope == .folder ? "Nothing marked in this folder yet" : "Nothing marked in this document yet")
            return
        }
        do {
            AnnotationExporter.share(try AnnotationExporter.write(snapshot, as: format))
        } catch {
            showToast("Couldn’t export")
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
            try? context.save()
            reloadAnnotations()
            showToast("Bookmark removed")
            return
        }
        guard let anchor = await reader.captureBookmark() else {
            showToast("Nothing here to bookmark")
            return
        }
        let bookmark = Annotation(folderID: folder.id, path: path, color: HighlightColor.yellow.rawValue, anchor: anchor)
        bookmark.kind = "bookmark"
        context.insert(bookmark)
        try? context.save()
        reloadAnnotations()
        showToast("Bookmarked")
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
            withAnimation(.snappy) {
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
            folder.lastDocumentPath = path
            folder.lastOpenedAt = .now
            docState = state
            // Controls show when the folder opens; moving to another document starts reading.
            if let previous = session.currentPath, previous != path { chromeVisible = false }
            session.currentPath = path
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
            try? context.save()
        } catch {
            showToast("Couldn’t open “\(session.title(for: path))”")
        }
    }

    private func handle(_ event: ReaderEvent) {
        switch event {
        case .rendered(let info):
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
        try? context.save()
        reloadAnnotations()
        reader.call("clearSelection")
        if editNote { sheet = .editAnnotation(annotation.id, focusNote: true) }
    }

    private func delete(_ annotation: Annotation) {
        context.delete(annotation)
        try? context.save()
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
        let fetched = try? context.fetch(descriptor).first
        if fetched != nil { print("[reader] annotation \(id) was missing from the in-memory list") }
        return fetched
    }

    // MARK: Flavour

    private func applyFlavour(document: String, folder folderChoice: String, repairs: Bool) {
        guard let path = session.currentPath else { return }
        let state = documentState(for: path)
        state.flavourOverride = document == "auto" ? nil : document
        state.repairsEnabled = repairs
        folder.flavourOverride = folderChoice == "auto" ? nil : folderChoice
        try? context.save()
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

    private func showToast(_ message: String) {
        withAnimation { toast = message }
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            withAnimation { if toast == message { toast = nil } }
        }
    }
}
