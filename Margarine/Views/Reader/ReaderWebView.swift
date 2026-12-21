import SwiftUI
import WebKit

/// The WKWebView that hosts reader.html.
struct ReaderWebView: UIViewRepresentable {
    let controller: ReaderController
    var background: UIColor
    var scrollEnabled: Bool = true
    /// The main reader: lays text out for the status bar being hidden (see `MargarineWebView.immersive`).
    var immersive: Bool = false
    /// The reader's controls, and with them the status bar, are hidden (see `MargarineWebView.barHidden`).
    var barHidden: Bool = true
    /// Offers Highlight and Add Note when text is selected (not the split view's second page).
    var annotates: Bool = true

    func makeUIView(context: Context) -> MargarineWebView {
        // Takes the page loaded ahead of time, if there is one (see ReaderPagePool).
        if let spare = ReaderPagePool.shared.take() {
            spare.schemeHandler.folderRoot = controller.schemeHandler.folderRoot
            controller.schemeHandler = spare.schemeHandler
            spare.webView.immersive = immersive
            spare.webView.controller = controller
            spare.webView.annotates = annotates
            spare.webView.barHidden = barHidden
            spare.webView.navigationDelegate = controller
            apply(to: spare.webView)
            controller.attach(spare.webView)
            spare.messages.connect(controller) // delivers the page's "ready" if it has already loaded
            return spare.webView
        }
        let messages = WeakMessageProxy()
        let webView = Self.makeWebView(schemeHandler: controller.schemeHandler, messages: messages)
        webView.controller = controller
        webView.immersive = immersive
        webView.annotates = annotates
        webView.barHidden = barHidden
        webView.navigationDelegate = controller
        apply(to: webView)
        controller.attach(webView)
        messages.connect(controller)
        webView.load(URLRequest(url: ReaderSchemeHandler.readerURL))
        return webView
    }

    static func makeWebView(schemeHandler: ReaderSchemeHandler, messages: WeakMessageProxy) -> MargarineWebView {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: "margarine")
        configuration.userContentController.add(messages, name: "margarine")
        configuration.dataDetectorTypes = []

        let webView = MargarineWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.allowsLinkPreview = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.keyboardDismissMode = .onDrag
        #if DEBUG
        webView.isInspectable = true
        #endif
        return webView
    }

    func updateUIView(_ webView: MargarineWebView, context: Context) {
        apply(to: webView)
        webView.barHidden = barHidden
    }

    private func apply(to webView: MargarineWebView) {
        webView.backgroundColor = background
        webView.scrollView.backgroundColor = background
        webView.scrollView.isScrollEnabled = scrollEnabled
        webView.scrollView.bounces = scrollEnabled
        webView.turnsPages = immersive && !scrollEnabled
    }

    static func dismantleUIView(_ webView: MargarineWebView, coordinator: ()) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "margarine")
    }
}

/// Adds Highlight / Add Note to the system text-selection menu.
final class MargarineWebView: WKWebView {
    weak var controller: ReaderController?
    private var reportedInsets: InsetsPayload?

    /// The main reader (not the expanded view of a block). It hides the status bar while the controls
    /// are hidden; text is always laid out as if the bar were hidden, so showing the controls (and the
    /// bar, over the text) never reflows the page. It is also the only one that can highlight.
    var immersive = false
    var annotates = true

    /// Whether the reader wants the status bar hidden. SwiftUI sets this before it asks UIKit to show
    /// or hide the bar, so it is right even while UIKit is still changing the safe area, when the
    /// status bar manager may not have caught up yet (on a device, the safe area could already include
    /// a bar that the manager still reported hidden, and the text reflowed around it).
    var barHidden = true {
        didSet {
            guard barHidden != oldValue else { return }
            // While the bar animates, the safe area can be either one: keep to what was measured
            // before, and measure again once it has settled.
            settleTimer?.invalidate()
            settleTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.settleTimer = nil
                    self?.reportInsets()
                }
            }
            reportInsets()
        }
    }
    private var settleTimer: Timer?

    /// Pages turn with sideways swipes. iOS's swipe-anywhere-to-go-back would take a fast swipe to
    /// the previous page and leave the reader for the Library, so it is off while pages turn. Back
    /// stays on the Back button and the swipe from the screen's edge.
    var turnsPages = false {
        didSet { if turnsPages != oldValue { updateBackSwipe() } }
    }
    private weak var backSwipe: UIGestureRecognizer?
    /// Readers turning pages on screen (the main page and split view's second): the gesture comes
    /// back only when none is left.
    private static var pageTurners: Set<ObjectIdentifier> = []

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateBackSwipe()
    }

    private func updateBackSwipe() {
        let id = ObjectIdentifier(self)
        if window != nil && turnsPages { Self.pageTurners.insert(id) } else { Self.pageTurners.remove(id) }
        if backSwipe == nil, window != nil {
            var responder: UIResponder? = self
            while let next = responder?.next {
                if let controller = next as? UIViewController, let navigation = controller.navigationController {
                    backSwipe = navigation.interactiveContentPopGestureRecognizer
                    break
                }
                responder = next
            }
        }
        backSwipe?.isEnabled = Self.pageTurners.isEmpty
    }

    /// Safe areas seen while the status bar was hidden, keyed by window size, so they can be used while
    /// the bar is showing.
    private static var hiddenBarSafeAreas: [String: UIEdgeInsets] = [:]

    override func layoutSubviews() {
        super.layoutSubviews()
        reportInsets()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        reportInsets()
    }

    /// Sends the *device* safe areas that overlap this view (status bar, home indicator, the Duo
    /// cover screen's side strip), not the navigation bar, so toggling controls never reflows text.
    func resendInsets() {
        reportedInsets = nil
        reportInsets()
    }

    private func reportInsets() {
        guard let window, let controller else { return }
        let size = window.bounds.size
        var safe = window.safeAreaInsets
        var cutoutTop = 0.0, cutoutBottom = 0.0

        if immersive {
            let key = "\(Int(size.width))x\(Int(size.height))"
            let systemHidden = window.windowScene?.statusBarManager?.isStatusBarHidden == true
            if barHidden && systemHidden, settleTimer != nil, let known = Self.hiddenBarSafeAreas[key] {
                safe = known // the bar is still going: what it leaves behind is known already
            } else if barHidden && systemHidden {
                Self.hiddenBarSafeAreas[key] = safe
            } else {
                safe = Self.hiddenBarSafeAreas[key] ?? Self.estimateHiddenBar(safe, size: size)
            }
            if let cutout = Self.coverCameraCutout(safe, size: size) {
                // The side inset that survives hiding the bar is only the camera at one end of the strip:
                // let text use the full width and keep clear of the camera vertically instead.
                safe.left = 0
                safe.right = 0
                if cutout.atTop { cutoutTop = cutout.reach } else { cutoutBottom = cutout.reach }
            }
        }

        let frame = convert(bounds, to: window)
        let payload = InsetsPayload(
            top: max(0, safe.top - frame.minY),
            left: max(0, safe.left - frame.minX),
            bottom: max(0, frame.maxY - (size.height - safe.bottom)),
            right: max(0, frame.maxX - (size.width - safe.right)),
            cutoutTop: max(0, cutoutTop - frame.minY),
            cutoutBottom: max(0, cutoutBottom - (size.height - frame.maxY))
        )
        guard payload != reportedInsets else { return }
        reportedInsets = payload
        controller.call("setInsets", payload)
    }

    /// Before the bar has been hidden at this size: on a large screen (the Duo's inner screen) the top
    /// and side insets are only the status strip, which goes away with the bar. It runs down the side
    /// in landscape and across the top in portrait. Only the home indicator stays. Small screens keep
    /// theirs (an iPhone's camera, the Duo cover's camera), and the cache corrects any wrong guess.
    private static func estimateHiddenBar(_ safe: UIEdgeInsets, size: CGSize) -> UIEdgeInsets {
        guard min(size.width, size.height) >= 500 else { return safe }
        var hidden = safe
        hidden.top = 0
        hidden.left = 0
        hidden.right = 0
        return hidden
    }

    /// The Duo cover screen: a side inset on a screen too square to be a slab iPhone in landscape (whose
    /// camera sits mid-edge). Its camera is a circle at one end of that side, reaching about 0.8 strip
    /// widths in from the edge (66 pt of an 84 pt strip, measured in the simulator). Portrait puts it at
    /// the top of the right-hand strip; in landscape it is at the top when the strip is on the left.
    private static func coverCameraCutout(_ safe: UIEdgeInsets, size: CGSize) -> (atTop: Bool, reach: Double)? {
        let side = max(safe.left, safe.right)
        let short = min(size.width, size.height), long = max(size.width, size.height)
        guard side > 0, (safe.left == 0) != (safe.right == 0), short < 500, long / short < 1.7 else { return nil }
        let portrait = size.height > size.width
        let stripOnRight = safe.right > 0
        return (atTop: portrait == stripOnRight, reach: (side * 0.8).rounded())
    }

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        // Only the main reader can highlight; the expanded view of a table or code block can't.
        guard controller != nil, immersive, annotates else { return }
        let highlight = UIAction(title: "Highlight", image: UIImage(systemName: "highlighter")) { [weak self] _ in
            self?.controller?.onEvent?(.menuHighlight(withNote: false))
        }
        let note = UIAction(title: "Add Note", image: UIImage(systemName: "note.text.badge.plus")) { [weak self] _ in
            self?.controller?.onEvent?(.menuHighlight(withNote: true))
        }
        let menu = UIMenu(title: "", options: .displayInline, children: [highlight, note])
        if builder.menu(for: .standardEdit) != nil {
            builder.insertChild(menu, atStartOfMenu: .standardEdit)
        } else {
            builder.insertChild(menu, atStartOfMenu: .root)
        }
    }
}

/// Opening a folder used to wait about half a second while iOS started a new web page process and
/// loaded the reader page into it. One reader page is loaded ahead of time instead, while the Library
/// is showing, and handed to the next reader that opens.
final class ReaderPagePool: NSObject, WKNavigationDelegate {
    static let shared = ReaderPagePool()

    struct Spare {
        let webView: MargarineWebView
        let schemeHandler: ReaderSchemeHandler
        let messages: WeakMessageProxy
    }

    private var spare: Spare?

    override init() {
        super.init()
        // A waiting page is a convenience: give its memory back as soon as iOS asks.
        NotificationCenter.default.addObserver(self, selector: #selector(dropSpare),
                                               name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    @objc private func dropSpare() { spare = nil }

    /// Loads a page if none is waiting. Cheap to call again.
    func prepare() {
        guard spare == nil else { return }
        let schemeHandler = ReaderSchemeHandler()
        let messages = WeakMessageProxy()
        let webView = ReaderWebView.makeWebView(schemeHandler: schemeHandler, messages: messages)
        webView.immersive = true
        webView.navigationDelegate = self
        webView.load(URLRequest(url: ReaderSchemeHandler.readerURL))
        spare = Spare(webView: webView, schemeHandler: schemeHandler, messages: messages)
    }

    func take() -> Spare? {
        defer { spare = nil }
        return spare
    }

    /// Prepares the next page shortly after `delay`, once whatever is on screen has settled.
    func prepare(after delay: Duration) {
        Task {
            try? await Task.sleep(for: delay)
            prepare()
        }
    }

    // iOS may end a waiting page's process to free memory: drop it, and load one when next needed.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if spare?.webView === webView { spare = nil }
    }
}
