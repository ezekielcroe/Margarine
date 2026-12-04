import SwiftUI
import WebKit

/// The WKWebView that hosts reader.html.
struct ReaderWebView: UIViewRepresentable {
    let controller: ReaderController
    var background: UIColor
    var scrollEnabled: Bool = true
    /// The main reader: lays text out for the status bar being hidden (see `MargarineWebView.immersive`).
    var immersive: Bool = false

    func makeUIView(context: Context) -> MargarineWebView {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(controller.schemeHandler, forURLScheme: "margarine")
        configuration.userContentController.add(WeakMessageProxy(controller), name: "margarine")
        configuration.dataDetectorTypes = []

        let webView = MargarineWebView(frame: .zero, configuration: configuration)
        webView.controller = controller
        webView.immersive = immersive
        webView.navigationDelegate = controller
        webView.isOpaque = false
        webView.allowsLinkPreview = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.keyboardDismissMode = .onDrag
        #if DEBUG
        webView.isInspectable = true
        #endif
        apply(to: webView)
        controller.attach(webView)
        webView.load(URLRequest(url: ReaderSchemeHandler.readerURL))
        return webView
    }

    func updateUIView(_ webView: MargarineWebView, context: Context) {
        apply(to: webView)
    }

    private func apply(to webView: WKWebView) {
        webView.backgroundColor = background
        webView.scrollView.backgroundColor = background
        webView.scrollView.isScrollEnabled = scrollEnabled
        webView.scrollView.bounces = scrollEnabled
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
            if window.windowScene?.statusBarManager?.isStatusBarHidden == true {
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

    /// Before the bar has been hidden at this size: on a large screen (the Duo's inner screen) a side
    /// inset is only the status strip, which goes away with the bar. Small screens keep theirs (an
    /// iPhone's camera in landscape, the Duo cover's camera), and the cache corrects any wrong guess.
    private static func estimateHiddenBar(_ safe: UIEdgeInsets, size: CGSize) -> UIEdgeInsets {
        guard min(size.width, size.height) >= 500 else { return safe }
        var hidden = safe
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
        guard controller != nil, immersive else { return }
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
