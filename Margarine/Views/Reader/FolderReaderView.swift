import SwiftUI
import SwiftData
import UniformTypeIdentifiers

enum ReaderSheet: Identifiable {
    /// Contents, bookmarks and highlights (the tab is `panelTab`).
    case contents, settings, flavour, info
    case editAnnotation(UUID, focusNote: Bool = false)

    var id: String {
        switch self {
        case .contents: "contents"
        case .settings: "settings"
        case .flavour: "flavour"
        case .info: "info"
        case .editAnnotation(let id, _): "edit-\(id)"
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
    private let item: String?

    @Environment(\.modelContext) private var context
    @Environment(SettingsStore.self) private var store
    @Environment(DeepLinkRouter.self) private var router
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var session: FolderSession
    @State private var reader = ReaderController()
    /// The controls around the page. A folder opens straight into its text; a tap brings them.
    @State private var chromeVisible = false
    @State private var sheet: ReaderSheet?
    @State private var panelVisible = false
    @State private var panelTab: PanelTab = .contents
    @State private var expanded: ExpandedBlock?
    /// A picture of that block, laid exactly over it: the full-screen view grows out of it and back.
    @State private var lifted: LiftedBlock?
    @Namespace private var blockZoom
    @State private var finish: Finish?
    @State private var clock = ReadingClock()
    @State private var pendingExternal: URL?
    @State private var annotations: [Annotation] = []
    @State private var unattachedIDs: Set<UUID> = []
    @State private var docState: DocumentState?
    @State private var renderedAt = Date.distantPast
    /// Counts calls to `open`: a read that finishes after a later one started is dropped.
    @State private var openCount = 0
    /// What was sent to the page for each neighbour (see `prefetchNeighbours`), to tell later whether
    /// the file or its highlights changed before the reader got there.
    @State private var neighbourSent: [String: NeighbourSnapshot] = [:]
    @State private var toast: String?
    @State private var felt = Felt()
    @State private var isWide = false
    @State private var findActive = false
    @State private var findQuery = ""
    @State private var findScope: FindScope = .document
    @State private var search = FolderSearchModel()
    /// A search result's line in the document being opened, to find from once it has rendered.
    @State private var pendingFindLine: Int?
    /// A result was just opened: the switch back to this document mustn't run Find again over it.
    @State private var skipNextFind = false
    @State private var showSpinner = false
    @State private var missing: MissingDocument?
    /// The Back pill shows after a jump (link, footnote, contents, search) until the reader goes back
    /// or reads on for a while; the bottom bar's Back button stays as long as there is somewhere to go.
    @State private var backPillVisible = false
    @State private var movesSinceJump = 0
    /// Where the reader was when Find opened: if a match takes them elsewhere, Back returns here.
    @State private var findOrigin: BackEntry?
    /// An annotation to show once the document being opened has rendered (from a link or search).
    @State private var pendingAnnotation: UUID?
    @State private var importingAnnotations = false
    /// Split view: a second page beside the main one, on a wide screen.
    @State private var second: SecondReader?
    @AppStorage("knowsReaderControls") private var knowsControls = false
    @AppStorage("exportGrouping") private var exportGrouping: AnnotationExport.Grouping = .heading

    /// `item`: a document or a book in the folder to open, rather than where it was left.
    init(folder: LibraryFolder, item: String? = nil) {
        self.folder = folder
        self.item = item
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
        presented
            .task { await start() }
            .task { await showChromeIfStuck() }
            // Only while the page covers the screen: the Library keeps its own light or dark, also while
            // the page opens out of it and closes back into it.
            .background {
                ScreenPresence {
                    store.activeReaderScheme = readerScheme
                } onLeaving: {
                    store.activeReaderScheme = nil
                }
            }
            .onChange(of: store.settings.theme) { _, _ in store.activeReaderScheme = readerScheme }
            .onDisappear {
                store.activeReaderScheme = nil
                creditReading(stopping: true)
                save()
                session.close()
                // Back in the Library: have a page ready for the next folder.
                ReaderPagePool.shared.prepare(after: .milliseconds(600))
            }
            .modifier(SettingsObserver(store: store, contrast: contrast, typeSize: typeSize, colorScheme: colorScheme,
                                       fonts: FontLibrary.shared.families, onSettings: pushSettings,
                                       onMetaPrefs: pushMetaPrefs, onTitles: { Task { await loadTitlesIfWanted() } }))
            // The controls go as a page starts to turn, rather than once it has landed.
            .onChange(of: reader.isTurning) { _, turning in
                if turning, chromeVisible, !voiceOver, sheet == nil { chromeVisible = false }
            }
            .onChange(of: router.pending) { _, _ in Task { await followPendingLink() } }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    _ = clock.tick() // reading starts again now
                    Task { await refreshFolder() }
                // Leaving the app may be the last chance: save the reading position now, not on autosave.
                case .background:
                    creditReading(stopping: true)
                    save()
                default: break
                }
            }
    }

    /// The page and everything presented over it.
    private var presented: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 700
            HStack(spacing: 0) {
                if wide, let second {
                    SplitReaderPane(
                        second: second,
                        title: second.controller.info?.title ?? second.path.map(session.title(for:)) ?? folder.displayTitle,
                        background: theme.background,
                        scrollEnabled: store.settings.mode == .scroll,
                        headings: second.controller.info?.headings ?? [],
                        marks: secondMarks(second),
                        barHidden: !chromeVisible
                    ) { line in
                        second.controller.call("goToLine", line)
                    } onGoToAnnotation: { mark in
                        second.controller.call("goToAnnotation", mark.id.uuidString)
                    } onSwap: {
                        Task { await swapSplit() }
                    } onClose: {
                        closeSplit()
                    }
                    .frame(width: geo.size.width / 2)
                    .transition(reduceMotion ? .opacity : .move(edge: .leading))
                    Divider()
                } else if wide && panelVisible {
                    companionPanel
                        .frame(width: geo.size.width / 2)
                        .transition(reduceMotion ? .opacity : .move(edge: .leading))
                    Divider()
                }
                readerArea
            }
            .onAppear { isWide = wide }
            .onChange(of: wide) { _, newValue in
                isWide = newValue
                if !newValue { closeSplit() }
            }
        }
        .background(theme.background.ignoresSafeArea())
        .navigationTitle(reader.info?.title ?? session.currentPath.map(session.title(for:)) ?? folder.lastDocumentTitle ?? folder.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .toolbar(chromeVisible ? .visible : .hidden, for: .navigationBar)
        .statusBarHidden(!chromeVisible)
        .sheet(item: $sheet) { sheetContent($0).preferredColorScheme(store.effectiveScheme) }
        .fullScreenCover(item: $expanded, onDismiss: {
            lifted = nil
            ReaderPagePool.shared.prepare(after: .milliseconds(600)) // for the next one
        }) { block in
            ExpandedBlockView(block: block, settings: settingsPayload, folderRoot: session.rootURL, background: theme.background)
                .preferredColorScheme(store.effectiveScheme)
                .navigationTransition(.zoom(sourceID: Self.expandedID, in: blockZoom))
        }
        .fullScreenCover(item: $finish) { finish in
            finishView(finish).preferredColorScheme(store.effectiveScheme)
        }
        .confirmationDialog("Open this link in your browser?", isPresented: externalBinding, titleVisibility: .visible, presenting: pendingExternal) { url in
            Button("Open in Browser") { openURL(url) }
            Button("Copy Link") { UIPasteboard.general.url = url; showToast("Link copied") }
        } message: { url in
            Text(url.absoluteString)
        }
        .overlay(alignment: .top) { toastView }
        .sensoryFeedback(trigger: felt) { _, new in new.feedback }
        .fileImporter(isPresented: $importingAnnotations, allowedContentTypes: [.json]) { result in
            if case .success(let url) = result { importAnnotations(from: url) }
        }
    }

    // MARK: Layout

    private var readerArea: some View {
        ZStack(alignment: .bottom) {
            ReaderWebView(
                controller: reader,
                background: UIColor(theme.background),
                scrollEnabled: store.settings.mode == .scroll,
                immersive: true,
                barHidden: !chromeVisible
            )
            .overlay(alignment: .topLeading) {
                if let lifted {
                    Image(uiImage: lifted.image)
                        .resizable()
                        .frame(width: lifted.frame.width, height: lifted.frame.height)
                        .matchedTransitionSource(id: Self.expandedID, in: blockZoom)
                        .offset(x: lifted.frame.minX, y: lifted.frame.minY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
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
                VStack(spacing: 8) {
                    if findScope != .document && !findQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                        SearchResultsPanel(scope: findScope, model: search, query: findQuery) { hit in
                            Task { await openSearchHit(hit) }
                        } onNoteHit: { hit in
                            Task { await openNoteHit(hit) }
                        }
                        .transition(.opacity)
                    }
                    FindBar(
                        query: $findQuery,
                        scope: $findScope,
                        scopeCount: scopeCount,
                        count: reader.findCount,
                        index: reader.findIndex,
                        hasMore: reader.findHasMore
                    ) { direction in
                        reader.call("findStep", direction)
                    } onDone: {
                        closeFind()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .transition(slide(.bottom))
                // Search as the reader types, once they pause.
                .task(id: "\(findScope.rawValue)|\(findQuery)") {
                    try? await Task.sleep(for: .milliseconds(180))
                    guard !Task.isCancelled else { return }
                    await runSearch()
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
            } else if backPillVisible && !session.backStack.isEmpty && missing == nil {
                backPill
                    .padding(.bottom, 8)
                    .transition(slide(.bottom))
            } else if reader.isPaged && missing == nil && session.currentPath != nil {
                Text(immersiveLabel)
                    .opacity(reader.isTurning ? 0 : 1)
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
        .overlay(alignment: .top) {
            if reader.isPaged, !chromeVisible, !reader.isBarePage, missing == nil, session.currentPath != nil {
                RunningHeader(book: bookTitle, chapter: documentTitle, columns: reader.lineFit?.columns ?? 1,
                              color: theme.foreground.opacity(0.5))
                    .opacity(reader.isTurning ? 0 : 1)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: reader.isTurning ? 0.08 : 0.2), value: reader.isTurning)
        .animation(.easeOut(duration: 0.2), value: chromeVisible)
        .animation(.easeOut(duration: 0.2), value: reader.selectionActive)
        .animation(.easeOut(duration: 0.2), value: findActive)
        .animation(.easeOut(duration: 0.2), value: backPillVisible)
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
            Text("It’s no longer in “\(folder.displayTitle)”. Your highlights in it are kept, in case it comes back.")
        } actions: {
            if let next = missing.replacement {
                Button("Open “\(session.title(for: next))”") { Task { await open(next) } }
                    .buttonStyle(.borderedProminent)
            }
            Button("Open Contents", systemImage: "list.bullet") { show(.contents) }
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
        ReaderBar(
            address: addressText,
            detail: progressDetail,
            whole: wholeName,
            position: overallPosition,
            enabled: session.currentPath != nil,
            hasPrevious: previousPath != nil,
            hasNext: nextPath != nil,
            backLabel: session.backStack.isEmpty ? nil : backLabel,
            titleAt: { point in
                span?.place(at: point).map { session.title(for: $0.path) } ?? documentTitle
            },
            onScrub: { point in Task { await scrub(to: point) } },
            onStep: { goToAdjacent(next: $0) },
            onBack: goBack,
            onCopyCitation: copyCitation,
            onCopyLink: copyLink
        )
    }

    /// Every button has a title as well as an icon: the bar shows the icon, and when the bar is too
    /// narrow for all of them (slab iPhones), iOS moves the last ones into a "…" menu, which lists
    /// them by title. With an image alone that menu has nothing to show and doesn't open.
    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            let bookmarked = !reader.visibleBookmarks.isEmpty
            Button(bookmarked ? "Remove Bookmark" : "Bookmark This Page",
                   systemImage: bookmarked ? "bookmark.fill" : "bookmark") {
                Task { await toggleBookmark() }
            }
            .disabled(session.currentPath == nil || missing != nil)
            .keyboardShortcut("d", modifiers: .command)
            .help(bookmarked ? "Remove bookmark" : "Bookmark this page")
            Button("Find in Page", systemImage: "magnifyingglass") { openFind() }
                .disabled(session.currentPath == nil || missing != nil)
                .keyboardShortcut("f", modifiers: .command)
                .help("Find in page")
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItemGroup(placement: .topBarTrailing) {
            if isWide {
                Button(second == nil ? "Open a Second Page" : "Close the Second Page",
                       systemImage: second == nil ? "rectangle.split.2x1" : "rectangle.split.2x1.fill") {
                    toggleSplit()
                }
                .disabled(session.currentPath == nil)
                .help(second == nil ? "Open a second page beside this one" : "Close the second page")
            }
            Button("Contents", systemImage: "list.bullet") { show(.contents) }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .help("Contents, bookmarks and highlights")
            Button("Format Text", systemImage: "textformat.size") { openFormat() }
                .help("Format text")
        }
    }

    private var companionPanel: some View {
        contentsPanel(dismissOnSelect: false)
            .background(theme.background)
    }

    /// Contents, bookmarks and highlights: the sheet on a narrow screen, the side panel on a wide one.
    private func contentsPanel(dismissOnSelect: Bool) -> some View {
        ContentsPanel(
            tab: $panelTab,
            title: folder.displayTitle,
            subtitle: session.tree?.byline,
            contents: ContentsList(
                nodes: session.contents,
                documents: session.documents,
                currentPath: session.currentPath,
                currentLine: reader.lastPosition?.line,
                currentHeading: reader.address?.heading,
                liveHeadings: reader.info?.headings.map { MarkdownOutline.Heading(line: $0.line, level: $0.level, text: $0.text) },
                headings: session.headings,
                finished: Set(documentStates().values.filter(\.finished).map(\.path)),
                onInfo: reader.info?.meta == nil ? nil : { sheet = .info }
            ) { node in
                openContentsEntry(node, dismiss: dismissOnSelect)
            } onSearchText: { query in
                searchText(query)
            }
        ) { tab in
            marksList(tab == .bookmarks ? .bookmarks : .highlights, dismissOnSelect: dismissOnSelect)
        } trailing: { tab in
            if tab != .contents {
                exportMenu
                    .labelStyle(.iconOnly)
                    .font(.title3)
            }
        }
        .task { await session.loadHeadings() }
    }

    /// Goes to a contents entry: a book's chapter from its start or at its anchor, a heading at its
    /// line, a Markdown file where it was left.
    private func openContentsEntry(_ node: ContentsNode, dismiss: Bool) {
        if dismiss { sheet = nil }
        guard let path = node.path else { return }
        let fromStart = session.isInBook(path)
        if path == session.currentPath {
            if let fragment = node.fragment {
                recordJump()
                reader.call("goToFragment", fragment)
            } else if let line = node.line {
                recordJump()
                reader.call("goToLine", line)
            } else if fromStart {
                recordJump()
                reader.call("goToStart")
            }
            return
        }
        if let fragment = node.fragment {
            Task { await open(path, fragment: fragment, pushBack: true) }
        } else if let line = node.line {
            Task { await open(path, position: ReaderPosition(line: line, frac: 0), pushBack: true) }
        } else {
            Task { await open(path, fromStart: fromStart, pushBack: true) }
        }
    }

    /// "Search the text" from the contents: the folder-wide Find, with what was typed.
    private func searchText(_ query: String) {
        sheet = nil
        if isWide { withAnimation(.easeOut(duration: 0.3)) { panelVisible = false } }
        findScope = .folder
        findQuery = query
        openFind()
    }

    @ViewBuilder
    private func marksList(_ show: AnnotationsList.Show, dismissOnSelect: Bool) -> some View {
        AnnotationsList(annotations: annotations, unattached: unattachedIDs, show: show,
                            onBookmarkPage: session.currentPath == nil ? nil : {
                                if dismissOnSelect { sheet = nil }
                                Task { await toggleBookmark() }
                            }) { annotation in
                if dismissOnSelect { sheet = nil }
                recordJump()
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

    @ViewBuilder
    private func sheetContent(_ sheet: ReaderSheet) -> some View {
        switch sheet {
        case .contents:
            // On the page's own paper: the glass sheet would show the text behind it, blurred, between rows.
            contentsPanel(dismissOnSelect: true)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(theme.background)
        case .settings:
            // Short, and the page behind is neither dimmed nor blocked, so every change is seen live.
            FormatPanel(flavour: reader.info.map(flavourLabel), lineFit: reader.lineFit) { self.sheet = .flavour }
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
                    recordJump()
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

    private var documentTitle: String {
        reader.info?.title ?? session.currentPath.map(session.title(for:)) ?? folder.lastDocumentTitle ?? folder.displayTitle
    }

    /// The book a chapter belongs to, or the folder.
    private var bookTitle: String {
        session.currentPath.flatMap { session.book(of: $0)?.title } ?? folder.displayTitle
    }

    /// "The Harbour · ¶12": the place, the same at any text size or screen.
    private var addressText: String {
        guard session.currentPath != nil else { return "" }
        let label = reader.address?.label ?? ""
        return label.isEmpty ? documentTitle : label
    }

    private var span: ReadingSpan? { session.currentPath.map(session.span(of:)) }

    /// How far through the book or folder, 0...1.
    private var overallPosition: Double {
        session.currentPath.flatMap { span?.overall(at: $0, progress: reader.progress) } ?? 0
    }

    private var overallPercent: String { "\(Int((overallPosition * 100).rounded()))%" }

    /// What the percentage is of; nothing for a document on its own.
    private var wholeName: String {
        guard let path = session.currentPath else { return "" }
        if session.isInBook(path) { return "of book" }
        return (span?.paths.count ?? 0) > 1 ? "of folder" : ""
    }

    /// "34% of book · 6 min left in chapter".
    private var progressDetail: String {
        guard let path = session.currentPath else { return "" }
        let percent = "\(overallPercent) \(wholeName)".trimmingCharacters(in: .whitespaces)
        guard let address = reader.address, address.totalWords > 0 else { return percent }
        let part = session.isInBook(path) ? "chapter" : "document"
        let left = address.wordsLeft == 0 ? "end of \(part)" : "\(max(address.minutesLeft, 1)) min left in \(part)"
        return "\(percent) · \(left)"
    }

    /// Paged mode with the controls hidden: the paragraph and how far through the whole.
    private var immersiveLabel: String {
        guard let para = reader.address?.para, para > 0 else { return overallPercent }
        return "¶\(para) · \(overallPercent)"
    }

    /// "Title, The Harbour, ¶12": for pasting into notes or a paper.
    private var citation: String {
        var parts = [documentTitle]
        if let address = reader.address {
            if !address.heading.isEmpty, address.heading != documentTitle { parts.append(address.heading) }
            if address.para > 0 { parts.append("¶\(address.para)") }
        }
        return parts.joined(separator: ", ")
    }

    private var backLabel: String {
        guard let label = session.backStack.last?.label, !label.isEmpty else { return "Back to where you were" }
        return "Back to \(label)"
    }

    /// Back to where a link, note or bookmark was followed from; × forgets those places.
    private var backPill: some View {
        HStack(spacing: 0) {
            Button { goBack() } label: {
                Label(backLabel, systemImage: "arrow.uturn.backward")
                    .lineLimit(1)
                    .padding(.leading, 16)
                    .padding(.trailing, 12)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            Divider().frame(height: 20)
            Button { forgetJumps() } label: {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Dismiss")
            .accessibilityHint("Forgets the place to go back to")
        }
        .font(.subheadline.weight(.medium))
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .padding(.horizontal, 24)
    }

    private func copyCitation() {
        UIPasteboard.general.string = citation
        showToast("Citation copied")
    }

    private func copyLink() {
        guard let path = session.currentPath else { return }
        UIPasteboard.general.url = DeepLink(folderID: folder.id, folderName: folder.name, path: path,
                                            line: reader.lastPosition?.line).url
        showToast("Link copied")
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
        if session.errorMessage != nil { chromeVisible = true } // the way back to the Library
        guard let tree = session.tree else { return }
        reader.call("setFolder", FolderPayload(files: tree.allPaths, signals: .init(obsidian: tree.hasObsidian)))
        if router.pending?.folderID == folder.id {
            await followPendingLink()
        } else if let path = startingPath {
            await open(path)
        }
        await loadTitlesIfWanted()
    }

    /// The item asked for (a book: where it was left, else its first chapter), or the folder's place.
    private var startingPath: String? {
        guard let item else { return session.initialPath }
        if session.contains(item) { return item }
        let chapters = session.documents.filter { $0.hasPrefix(item + "/") }
        guard let first = chapters.first else {
            showToast("“\(session.title(for: item))” isn’t in this folder any more")
            return session.initialPath
        }
        if let last = folder.lastDocumentPath, chapters.contains(last) { return last }
        let states = documentStates()
        return chapters.compactMap { states[$0] }.max { ($0.lastOpenedAt ?? .distantPast) < ($1.lastOpenedAt ?? .distantPast) }?.path ?? first
    }

    /// With nothing to read yet (a slow folder, a book coming down from iCloud), show the way back.
    private func showChromeIfStuck() async {
        try? await Task.sleep(for: .seconds(1.5))
        if !Task.isCancelled, session.currentPath == nil { chromeVisible = true }
    }

    /// The first time a document opens, say where the controls went.
    private func hintAtControls() {
        guard !knowsControls, !chromeVisible else { return }
        knowsControls = true
        showToast(Self.controlsHint)
    }

    private static let controlsHint = "Tap the page to show the controls"

    /// The slider was let go at a point along the book or folder: go there, with a way back.
    private func scrub(to point: Double) async {
        guard let current = session.currentPath, let place = span?.place(at: point) else { return }
        if place.path == current {
            recordJump()
            reader.call("goToProgress", place.progress)
        } else {
            await open(place.path, progress: place.progress, pushBack: true, keepChrome: true)
        }
    }

    /// A margarine:// link to a place in this folder (see DeepLink).
    private func followPendingLink() async {
        guard let link = router.pending, link.folderID == folder.id, session.tree != nil else { return }
        router.pending = nil
        guard session.contains(link.path) else {
            showToast("“\(session.title(for: link.path))” isn’t in this folder any more")
            if session.currentPath == nil, let path = session.initialPath { await open(path) }
            return
        }
        sheet = nil
        await go(to: link.path, line: link.line, annotation: link.annotationID)
    }

    /// Jumps to a place, in this document or another one, remembering where the reader was.
    private func go(to path: String, line: Int?, annotation: UUID? = nil) async {
        if path == session.currentPath {
            recordJump()
            if let annotation { reader.call("goToAnnotation", annotation.uuidString) }
            else if let line { reader.call("goToLine", line) }
        } else {
            pendingAnnotation = annotation
            await open(path, position: line.map { ReaderPosition(line: $0, frac: 0) }, pushBack: session.currentPath != nil)
        }
    }

    private func loadTitlesIfWanted() async {
        guard store.documentPrefs.showFrontMatterTitles, session.tree != nil else { return }
        await session.loadFrontMatterTitles()
    }

    private func refreshFolder() async {
        guard session.tree != nil else { return }
        let before = session.documents
        await session.refresh()
        search.invalidate()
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
        } onImport: {
            sheet = nil
            importingAnnotations = true
        }
    }

    private var exportOptions: AnnotationExport.MarkdownOptions {
        AnnotationExport.MarkdownOptions(grouping: exportGrouping)
    }

    private func importAnnotations(from url: URL) {
        do {
            let summary = try AnnotationExporter.importFile(url, into: folder, session: session, context: context)
            reloadAnnotations()
            var message = summary.added == 0 ? "Nothing new to import" : "Imported \(summary.added) annotation\(summary.added == 1 ? "" : "s")"
            if summary.alreadyHere > 0 { message += ". \(summary.alreadyHere) were already here." }
            if !summary.missingDocuments.isEmpty {
                message += " \(summary.missingDocuments.count) document\(summary.missingDocuments.count == 1 ? " isn’t" : "s aren’t") in this folder; their notes are kept."
            }
            showToast(message)
        } catch {
            showToast(error.localizedDescription)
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
            AnnotationExporter.share(try AnnotationExporter.write(snapshot, as: format, options: exportOptions))
        } catch {
            showToast("Couldn’t create the export file. Try again.")
        }
    }

    // MARK: The end

    /// `path` ends its book, or the folder.
    private func isLast(_ path: String) -> Bool {
        session.book(of: path)?.last ?? (session.next(after: path) == nil)
    }

    /// The reader went on past the last page: the closing screen.
    private func showFinish(at path: String) {
        creditReading()
        let book = session.bookPath(of: path)
        let isWhole = book == nil || folder.isBook
        let paths = Set(isWhole ? session.documents : session.span(of: path).paths)
        let marks = allAnnotations().filter { paths.contains($0.path) }
        if isWhole { folder.progress = 1 }
        save()
        finish = Finish(
            title: bookTitle,
            author: isWhole ? session.tree?.byline : nil,
            isBook: book != nil,
            isWhole: isWhole,
            seconds: documentStates().values.filter { paths.contains($0.path) }.reduce(0) { $0 + $1.secondsRead },
            highlights: marks.filter(\.isHighlight).count,
            notes: marks.filter { !$0.note.isEmpty }.count,
            next: session.next(after: path).map { ($0, session.title(for: $0)) },
            first: session.span(of: path).paths.first
        )
    }

    private func finishView(_ finish: Finish) -> some View {
        FinishView(finish: finish, folder: folder, background: theme.background) { next in
            self.finish = nil
            Task { await open(next, fromStart: true) }
        } onRestart: { first in
            self.finish = nil
            Task { await open(first, fromStart: true) }
        } onExport: { format in
            Task { await export(.folder, as: format) }
        } onLibrary: {
            self.finish = nil
            dismiss()
        }
    }

    /// Adds the time since the last sign of reading to the open document.
    private func creditReading(stopping: Bool = false) {
        let seconds = stopping ? clock.stop() : clock.tick()
        docState?.secondsRead += seconds
    }

    private static let expandedID = "expanded"

    /// Opens a table, picture, code block or equation full screen, out of its place on the page.
    /// `shift`: how far left of the main page the page it is on lies (the second page).
    private func expand(_ block: ExpandedBlock, on page: ReaderController, shift: CGFloat = 0) {
        guard expanded == nil, lifted == nil else { return }
        Task {
            if !reduceMotion, let image = await page.snapshot(of: block.frame) {
                lifted = LiftedBlock(image: image, frame: block.frame.offsetBy(dx: -shift, dy: 0))
                // The picture has to be on screen before the transition looks for it.
                try? await Task.sleep(for: .milliseconds(40))
            }
            expanded = block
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
        felt.play(.impact(weight: .light))
        showToast("Page bookmarked")
    }

    private func openFormat() {
        chromeVisible = false // clear the view onto the page
        sheet = .settings
    }

    private func openFind() {
        sheet = nil
        if !findActive, let path = session.currentPath {
            findOrigin = BackEntry(path: path, position: reader.lastPosition, label: reader.address?.label)
        }
        findActive = true
        if !findQuery.isEmpty { reader.call("find", findQuery) }
    }

    /// Results in the Find bar for a folder or notes search.
    private var scopeCount: Int? {
        switch findScope {
        case .document: nil
        case .folder: search.lastQuery == findQuery ? search.result?.count : nil
        case .notes: search.lastQuery == findQuery ? search.noteCount : nil
        }
    }

    private func runSearch() async {
        switch findScope {
        case .document:
            if skipNextFind { skipNextFind = false; return }
            reader.call("find", findQuery)
        case .folder:
            reader.call("clearFind")
            await search.indexIfNeeded(session)
            await search.searchFolder(findQuery)
        case .notes:
            reader.call("clearFind")
            search.searchNotes(findQuery, folderID: folder.id, session: session, context: context)
        }
    }

    /// A folder search result: opens its document at the match, then Find carries on there.
    private func openSearchHit(_ hit: FolderSearch.Hit) async {
        dismissKeyboard()
        skipNextFind = true
        findScope = .document
        if hit.path == session.currentPath {
            recordJump()
            reader.call("findAt", FindAtPayload(query: findQuery, line: hit.line))
        } else {
            pendingFindLine = hit.line
            await open(hit.path, position: ReaderPosition(line: hit.line, frac: 0), pushBack: true)
        }
    }

    private func openNoteHit(_ hit: FolderSearchModel.NoteHit) async {
        dismissKeyboard()
        closeFind()
        await go(to: hit.path, line: hit.line, annotation: hit.id)
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func closeFind() {
        findActive = false
        findQuery = ""
        findScope = .document
        reader.call("clearFind")
        // Matches took the reader somewhere else: Back returns to where the search started.
        if let origin = findOrigin, origin.path != session.currentPath || origin.position?.line != reader.lastPosition?.line {
            pushBack(origin)
        }
        findOrigin = nil
    }

    /// Remembers the current place before a jump (a link, footnote, contents entry, search result,
    /// annotation or deep link), so Back returns to it. Page turns and next/previous document aren't
    /// jumps: they're reading on.
    private func recordJump() {
        guard let path = session.currentPath else { return }
        pushBack(BackEntry(path: path, position: reader.lastPosition, label: reader.address?.label))
    }

    private func pushBack(_ entry: BackEntry) {
        if let last = session.backStack.last, last.path == entry.path, last.position?.line == entry.position?.line { return }
        session.backStack.append(entry)
        if session.backStack.count > 50 { session.backStack.removeFirst() }
        backPillVisible = true
        movesSinceJump = 0
    }

    private func pushMetaPrefs() {
        reader.call("setMetaPrefs", store.documentPrefs.payload)
        second?.controller.call("setMetaPrefs", store.documentPrefs.payload)
    }

    private func pushSettings() {
        reader.call("applySettings", settingsPayload)
        second?.controller.call("applySettings", settingsPayload)
    }

    private var settingsPayload: ReaderSettingsPayload {
        store.settings.payload(colorScheme, contrast: contrast == .increased, typeSize: typeSize,
                               fontFace: FontLibrary.shared.family(id: store.settings.userFontID)?.payload)
    }

    /// Contents, bookmarks and highlights: the side panel on a wide screen (the same button closes
    /// it), else the sheet. Opens on the tab last used.
    private func show(_ sheetKind: ReaderSheet) {
        if isWide, case .contents = sheetKind {
            withAnimation(.easeOut(duration: 0.3)) {
                second = nil // the panel and the second page share the left half
                panelVisible.toggle()
            }
        } else {
            sheet = sheetKind
        }
    }

    /// A book's chapters are converted to plain Markdown, so the folder's choice (made for its own
    /// files) doesn't apply to them; the document's own choice still does.
    private func flavour(for path: String, state: DocumentState) -> String {
        state.flavourOverride ?? (session.isInBook(path) ? "gfm" : folder.flavourOverride ?? "auto")
    }

    private func open(_ path: String, position: ReaderPosition? = nil, atEnd: Bool = false, progress: Double? = nil,
                      fragment: String? = nil, fromStart: Bool = false, pushBack: Bool = false, keepChrome: Bool = false) async {
        if pushBack { recordJump() }
        openCount += 1
        let thisOpen = openCount
        var path = path
        if session.isUnopenedBook(path) {
            // A book still in iCloud: download it, list its chapters and open the first.
            showToast("Downloading “\(session.title(for: path))”…")
            path = await session.downloadBook(path)
            search.invalidate()
            guard thisOpen == openCount else { return }
            if let tree = session.tree {
                reader.call("setFolder", FolderPayload(files: tree.allPaths, signals: .init(obsidian: tree.hasObsidian)))
            }
        }
        do {
            let text = try await session.read(path)
            guard thisOpen == openCount else { return } // another document was asked for meanwhile
            let state = becomeCurrent(path, keepChrome: keepChrome)
            let restore: ReaderPosition? = (fromStart || atEnd || fragment != nil) ? nil : (position ?? state.position)
            reader.call("render", RenderPayload(
                path: path,
                markdown: text,
                flavour: flavour(for: path, state: state),
                repairs: state.repairsEnabled,
                position: restore,
                atEnd: atEnd,
                progress: progress,
                fragment: fragment,
                annotations: annotations.map(\.dto),
                next: session.next(after: path).map { .init(title: session.title(for: $0)) },
                book: session.book(of: path)
            ))
            save()
        } catch {
            guard thisOpen == openCount else { return }
            if session.currentPath == nil { chromeVisible = true }
            showToast("Couldn’t open “\(session.title(for: path))”. Make sure it’s downloaded, then try again.")
        }
    }

    /// Makes `path` the open document: its state, highlights and the folder's "last read". Rendering
    /// is the caller's job (or already done, when the page moved on to a neighbour by itself).
    @discardableResult
    private func becomeCurrent(_ path: String, keepChrome: Bool = false) -> DocumentState {
        creditReading() // to the document being left
        let state = documentState(for: path)
        state.lastOpenedAt = .now
        // For the Library's "Continue:" line, until the page reports a title of its own. A chapter's
        // file name says nothing, so a book's chapters use the title from its contents.
        if folder.lastDocumentPath != path || folder.lastDocumentTitle == nil {
            folder.lastDocumentTitle = session.isInBook(path) ? session.title(for: path) : nil
        }
        folder.lastDocumentPath = path
        folder.lastOpenedAt = .now
        docState = state
        // Opening a document starts reading: the controls stay away until a tap. VoiceOver can't see
        // a page to tap, so there they stay.
        if session.currentPath != path, !keepChrome { chromeVisible = voiceOver }
        session.currentPath = path
        missing = nil
        annotations = fetchAnnotations(for: path)
        unattachedIDs = []
        renderedAt = .now
        return state
    }

    /// Reads the documents either side of the open one and hands them to the page, so a page turn
    /// past either end shows the neighbour at once instead of waiting for the file. Books still in
    /// iCloud are left out (opening one downloads it first).
    private func prefetchNeighbours() async {
        guard let current = session.currentPath else { return }
        let thisOpen = openCount
        var snapshots: [String: NeighbourSnapshot] = [:]
        func neighbour(_ path: String?, atEnd: Bool) async -> RenderPayload? {
            guard let path, !session.isUnopenedBook(path),
                  let text = try? await session.read(path) else { return nil }
            // Read the stored state without creating one: only opening a document records it.
            let key = DocumentState.key(folderID: folder.id, path: path)
            let state = try? context.fetch(FetchDescriptor<DocumentState>(predicate: #Predicate { $0.key == key })).first
            let dtos = fetchAnnotations(for: path).map(\.dto)
            snapshots[path] = NeighbourSnapshot(text: text, annotations: dtos)
            return RenderPayload(
                path: path,
                markdown: text,
                flavour: state?.flavourOverride ?? (session.isInBook(path) ? "gfm" : folder.flavourOverride ?? "auto"),
                repairs: state?.repairsEnabled ?? true,
                position: nil,
                atEnd: atEnd,
                fragment: nil,
                annotations: dtos,
                next: session.next(after: path).map { .init(title: session.title(for: $0)) },
                book: session.book(of: path)
            )
        }
        let next = await neighbour(session.next(after: current), atEnd: false)
        let prev = await neighbour(session.previous(before: current), atEnd: true)
        guard thisOpen == openCount, session.currentPath == current else { return }
        neighbourSent = snapshots
        reader.call("setNeighbours", NeighboursPayload(forPath: current, next: next, prev: prev))
    }

    /// The page already rendered `path` from its neighbour copy: catch up here without rendering
    /// again, then check the copy was still current.
    private func adoptNeighbour(_ path: String, next: Bool) {
        guard session.contains(path) else { return }
        openCount += 1
        let thisOpen = openCount
        let sent = neighbourSent[path]
        becomeCurrent(path)
        save()
        let dtos = annotations.map(\.dto)
        if let sent, sent.annotations != dtos { reader.call("setAnnotations", dtos) }
        // The file may have been edited since it was read: if so, show the new text.
        Task {
            guard let sent, let text = try? await session.read(path), thisOpen == openCount, text != sent.text else { return }
            if let position = reader.lastPosition { await open(path, position: position) }
            else { await open(path, atEnd: !next, fromStart: next) }
        }
    }

    private func handle(_ event: ReaderEvent) {
        switch event {
        case .rendered(let info):
            if let path = session.currentPath, folder.lastDocumentPath == path, folder.lastDocumentTitle != info.title,
               info.title != nil || !session.isInBook(path) {
                folder.lastDocumentTitle = info.title // for the Library's "Continue:" line
            }
            // Controls stay put until the reader turns a page, scrolls or taps: nothing
            // disappears on a timer from under a finger that is reaching for it.
            unattachedIDs = Set(info.unattached.compactMap(UUID.init(uuidString:)))
            storeParagraphs(ReaderController.paras(info.paras))
            // Keep searching for the same words in the next document (from a search result's line).
            if findActive, !findQuery.isEmpty, findScope == .document {
                if let line = pendingFindLine {
                    reader.call("findAt", FindAtPayload(query: findQuery, line: line))
                } else {
                    reader.call("find", findQuery)
                }
            }
            pendingFindLine = nil
            if let id = pendingAnnotation {
                pendingAnnotation = nil
                reader.call("goToAnnotation", id.uuidString)
            }
            hintAtControls()
            ReaderPagePool.shared.prepare(after: .seconds(1)) // for a table or picture opened full screen
            Task { await prefetchNeighbours() }
        case .position(let position, let progress, let byUser):
            if byUser { creditReading() }
            if let docState {
                docState.line = position.line
                docState.frac = position.frac
                docState.progress = progress
                // Reading to the last page finishes a document; opening a short one, all of it on
                // screen at once, doesn't (going on past its end does, below).
                if byUser, progress >= 0.98 { docState.finished = true }
            }
            if let path = session.currentPath, folder.lastDocumentPath == path,
               let overall = session.overallProgress(at: path, progress: progress), folder.progress != overall {
                folder.progress = overall
            }
            // Reading on (scrolling, turning a page) puts the controls away.
            if byUser, chromeVisible, !voiceOver, sheet == nil, Date.now.timeIntervalSince(renderedAt) > 1.0 {
                chromeVisible = false
            }
            // ...and, after a while, the Back pill (Back stays in the bottom bar).
            if byUser, backPillVisible {
                movesSinceJump += 1
                if movesSinceJump > 8 { backPillVisible = false }
            }
        case .tap:
            chromeVisible.toggle()
            if chromeVisible, toast == Self.controlsHint { withAnimation { toast = nil } }
        case .metaTapped:
            sheet = .info
        case .edge(let next):
            if next { docState?.finished = true }
            if next, let path = session.currentPath, isLast(path) { showFinish(at: path) } else { goToAdjacent(next: next) }
        case .advanced(let path, let next):
            if next { docState?.finished = true } // the document being left
            felt.play(.selection) // a new chapter
            adoptNeighbour(path, next: next)
        case .open(let path, let fragment):
            if path == session.currentPath {
                recordJump()
                if let fragment { reader.call("goToFragment", fragment) }
            } else if session.contains(path) {
                Task { await open(path, fragment: fragment, pushBack: true) }
            }
        case .external(let url):
            pendingExternal = url
        case .annotationTapped(let id):
            sheet = .editAnnotation(id)
        case .annotationsPainted(let ids, let paras):
            unattachedIDs = Set(ids)
            storeParagraphs(paras)
        case .footnoteBack(let fragment):
            // The ↩ after a footnote returns to where it was opened from, as Back does.
            if session.backStack.last?.path == session.currentPath { goBack() } else { reader.call("goToFragment", fragment) }
        case .expand(let block):
            expand(block, on: reader)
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

    /// The reader is staying here: the pill goes, and so does the bar's ↩ button.
    private func forgetJumps() {
        session.backStack.removeAll()
        backPillVisible = false
    }

    private func goBack() {
        guard let entry = session.backStack.popLast() else { return }
        backPillVisible = false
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
        felt.play(.impact(flexibility: .soft))
        if editNote { sheet = .editAnnotation(annotation.id, focusNote: true) }
    }

    /// Keeps each annotation's paragraph number current, for exports and the lists.
    private func storeParagraphs(_ paras: [UUID: Int]) {
        var changed = false
        for annotation in annotations {
            if let n = paras[annotation.id], n != annotation.paragraph {
                annotation.paragraph = n
                changed = true
            }
        }
        if changed { save() }
    }

    private func delete(_ annotation: Annotation) {
        context.delete(annotation)
        save()
        reloadAnnotations()
    }

    /// The store is the single source of truth: re-read it after every change rather than
    /// patching the in-memory list, so the page, the list and the editor never disagree.
    private func reloadAnnotations() {
        AutoExport.shared.schedule(folder: folder, session: session, context: context, options: exportOptions)
        guard let path = session.currentPath else { return }
        annotations = fetchAnnotations(for: path)
        reader.call("setAnnotations", annotations.map(\.dto))
        if let second, let secondPath = second.path {
            second.controller.call("setAnnotations", fetchAnnotations(for: secondPath).map(\.dto))
        }
    }

    // MARK: Split view

    private func toggleSplit() {
        if second == nil { openSplit() } else { closeSplit() }
    }

    /// Opens the second page at the same place as the main one; the reader then moves either.
    private func openSplit() {
        guard let path = session.currentPath, let tree = session.tree else { return }
        let pane = SecondReader()
        pane.controller.onEvent = { event in handleSecond(event, in: pane) }
        pane.controller.schemeHandler.folderRoot = session.rootURL
        pane.controller.call("applySettings", settingsPayload)
        pane.controller.call("setMetaPrefs", store.documentPrefs.payload)
        pane.controller.call("setFolder", FolderPayload(files: tree.allPaths, signals: .init(obsidian: tree.hasObsidian)))
        withAnimation(.easeOut(duration: 0.3)) {
            panelVisible = false
            second = pane
        }
        Task { await openSecond(path, position: reader.lastPosition, in: pane) }
    }

    private func closeSplit() {
        guard second != nil else { return }
        withAnimation(.easeOut(duration: 0.3)) { second = nil }
    }

    private func openSecond(_ path: String, position: ReaderPosition? = nil, atEnd: Bool = false,
                            fragment: String? = nil, in pane: SecondReader) async {
        pane.opens += 1
        let thisOpen = pane.opens
        do {
            let text = try await session.read(path)
            guard thisOpen == pane.opens else { return }
            let state = documentState(for: path)
            pane.path = path
            pane.controller.call("render", RenderPayload(
                path: path,
                markdown: text,
                flavour: flavour(for: path, state: state),
                repairs: state.repairsEnabled,
                position: position,
                atEnd: atEnd,
                fragment: fragment,
                annotations: fetchAnnotations(for: path).map(\.dto),
                next: session.next(after: path).map { .init(title: session.title(for: $0)) },
                book: session.book(of: path)
            ))
        } catch {
            guard thisOpen == pane.opens else { return }
            showToast("Couldn’t open “\(session.title(for: path))”. Make sure it’s downloaded, then try again.")
        }
    }

    /// The second page reads; highlighting and notes stay with the main page.
    private func handleSecond(_ event: ReaderEvent, in pane: SecondReader) {
        switch event {
        case .open(let path, let fragment):
            if path == pane.path {
                if let fragment { pane.controller.call("goToFragment", fragment) }
            } else if session.contains(path) {
                Task { await openSecond(path, fragment: fragment, in: pane) }
            }
        case .footnoteBack(let fragment):
            pane.controller.call("goToFragment", fragment)
        case .edge(let next):
            guard let current = pane.path else { return }
            if next, let path = session.next(after: current) {
                Task { await openSecond(path, in: pane) }
            } else if !next, let path = session.previous(before: current) {
                Task { await openSecond(path, atEnd: true, in: pane) }
            }
        case .external(let url):
            pendingExternal = url
        case .annotationTapped(let id):
            sheet = .editAnnotation(id)
        case .expand(let block):
            expand(block, on: pane.controller, shift: block.pageWidth)
        case .copy(let text):
            UIPasteboard.general.string = text
            showToast("Copied")
        case .missingLink(let href):
            showToast("“\(href)” isn’t in this folder")
        case .contentProcessRestarted:
            pane.controller.call("applySettings", settingsPayload)
            pane.controller.call("setMetaPrefs", store.documentPrefs.payload)
            if let tree = session.tree {
                pane.controller.call("setFolder", FolderPayload(files: tree.allPaths, signals: .init(obsidian: tree.hasObsidian)))
            }
            if let path = pane.path { Task { await openSecond(path, position: pane.controller.lastPosition, in: pane) } }
        default:
            break
        }
    }

    /// The two pages change places, each keeping its position.
    private func swapSplit() async {
        guard let pane = second, let mainPath = session.currentPath, let otherPath = pane.path else { return }
        let mainPosition = reader.lastPosition
        let otherPosition = pane.controller.lastPosition
        await open(otherPath, position: otherPosition, pushBack: true)
        await openSecond(mainPath, position: mainPosition, in: pane)
    }

    private func secondMarks(_ pane: SecondReader) -> [Annotation] {
        guard let path = pane.path else { return [] }
        let list = path == session.currentPath ? annotations : fetchAnnotations(for: path)
        return list.filter(\.isBookmark)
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

    private func allAnnotations() -> [Annotation] {
        let folderID = folder.id
        return (try? context.fetch(FetchDescriptor<Annotation>(predicate: #Predicate { $0.folderID == folderID }))) ?? []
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

/// Sends the reading settings to the page whenever they, or the system settings they depend on, change.
private struct SettingsObserver: ViewModifier {
    let store: SettingsStore
    let contrast: ColorSchemeContrast
    let typeSize: DynamicTypeSize
    let colorScheme: ColorScheme
    let fonts: [FontLibrary.Family]
    let onSettings: () -> Void
    let onMetaPrefs: () -> Void
    let onTitles: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: store.settings) { _, _ in onSettings() }
            .onChange(of: store.documentPrefs.showTitleBlock) { _, _ in onMetaPrefs() }
            .onChange(of: store.documentPrefs.fieldVisibility) { _, _ in onMetaPrefs() }
            .onChange(of: store.documentPrefs.showFrontMatterTitles) { _, _ in onTitles() }
            .onChange(of: colorScheme) { _, _ in onSettings() }
            .onChange(of: contrast) { _, _ in onSettings() }
            .onChange(of: typeSize) { _, _ in if store.settings.followSystemSize { onSettings() } }
            .onChange(of: fonts) { _, _ in onSettings() }
    }
}

/// A block opened full screen: how it looked on the page, and where.
private struct LiftedBlock {
    var image: UIImage
    var frame: CGRect
}

/// The last thing to be felt; playing the same feedback twice is still a change.
private struct Felt: Equatable {
    private(set) var feedback: SensoryFeedback?
    private var times = 0

    mutating func play(_ feedback: SensoryFeedback) {
        self.feedback = feedback
        times += 1
    }
}

/// A neighbour as it was sent to the page: its text and highlights at the time.
private struct NeighbourSnapshot {
    var text: String
    var annotations: [AnnotationDTO]
}
