import SwiftUI
import WebKit
import QuickLook

/// A WKWebView showing a rendered page (the feed or one post). Links inside it
/// (`oj-action://…`) open or edit entries, show a tag, or open a photo in Quick Look; http(s) links open in Safari; anything else is
/// blocked. Photos come from the display-copy cache through `ojfile://`, and page
/// content runs no JavaScript and loads nothing from the web.
struct WebPage: UIViewRepresentable {
    var html: String
    var root: URL?
    /// When this changes the page scrolls to the top; otherwise the scroll
    /// position is kept across reloads (e.g. when a partner's entry syncs in).
    var scrollKey: AnyHashable = 0
    var onOpen: ((URL) -> Void)? = nil
    var onEdit: ((URL) -> Void)? = nil
    var onTag: ((String) -> Void)? = nil
    /// Called once the page has been drawn (or failed to load).
    var onLoaded: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(context.coordinator.files, forURLScheme: LocalFileSchemeHandler.scheme)
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.dataDetectorTypes = []
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.allowsLinkPreview = false
        context.coordinator.watch(view)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let c = context.coordinator
        c.parent = self
        c.files.root = root
        guard html != c.lastHTML else { return }
        let keepScroll = c.lastHTML != nil && scrollKey == c.lastScrollKey
        c.lastHTML = html
        c.lastScrollKey = scrollKey
        if !keepScroll { c.leftAtY = 0 }
        if c.pageLost { return c.redraw() }
        // A page still loading hasn't got back to its place yet: keep aiming for it.
        let y = c.pendingScrollY > 0 ? c.pendingScrollY : view.scrollView.contentOffset.y
        c.pendingScrollY = keepScroll ? y : 0
        view.loadHTMLString(html, baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let files = LocalFileSchemeHandler()
        var parent: WebPage?
        var lastHTML: String?
        var lastScrollKey: AnyHashable?
        var pendingScrollY: CGFloat = 0

        // MARK: Pages iOS has dropped

        private weak var view: WKWebView?
        /// The page was lost and has yet to be drawn again.
        fileprivate private(set) var pageLost = false
        private var lastRedraw = Date.distantPast
        /// Where the page was scrolled to when the app was left (WebKit forgets).
        fileprivate var leftAtY: CGFloat = 0
        private var returned = Date.distantPast

        func watch(_ view: WKWebView) {
            self.view = view
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(appLeft),
                               name: UIApplication.willResignActiveNotification, object: nil)
            for name in [UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] {
                center.addObserver(self, selector: #selector(appReturned), name: name, object: nil)
            }
        }

        /// iOS ends the process that draws the page to free memory, mostly while the
        /// app is in the background. WebKit can't reload a page made from a string,
        /// so it would stay blank: draw it again, once the app is in use.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            pageLost = true
            // Lost while in use, not while away: that place is out of date.
            if UIApplication.shared.applicationState == .active, Date().timeIntervalSince(returned) > 5 { leftAtY = 0 }
            // Lost again straight away: wait for the next return rather than loop.
            guard UIApplication.shared.applicationState != .background,
                  Date().timeIntervalSince(lastRedraw) > 5 else { return }
            redraw()
        }

        @objc private func appLeft() {
            guard !pageLost, let view else { return }
            leftAtY = pendingScrollY > 0 ? pendingScrollY : view.scrollView.contentOffset.y
        }

        @objc private func appReturned() {
            returned = Date()
            if pageLost { redraw() }
        }

        fileprivate func redraw() {
            guard let view, let lastHTML else { return }
            pageLost = false
            lastRedraw = Date()
            pendingScrollY = leftAtY
            view.loadHTMLString(lastHTML, baseURL: nil)
        }

        // MARK: Loading

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent?.onLoaded?()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent?.onLoaded?()
            restoreScroll(webView)
        }

        /// Goes back to `pendingScrollY`. The page can take a moment to get its full
        /// height (most of all after iOS dropped it), so this tries again for up to
        /// 3 s, until it has stayed there, or the reader scrolls.
        private func restoreScroll(_ webView: WKWebView, attempt: Int = 0) {
            let scroll = webView.scrollView
            guard pendingScrollY > 0 else { return }
            if scroll.isTracking || scroll.isDragging || scroll.isDecelerating { return pendingScrollY = 0 }
            let y = pendingScrollY
            let maxY = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            if attempt > 0, maxY >= y, abs(scroll.contentOffset.y - y) < 1 { return pendingScrollY = 0 }
            let last = attempt == 30
            if maxY >= y || last { scroll.setContentOffset(CGPoint(x: 0, y: min(y, maxY)), animated: false) }
            if last { return pendingScrollY = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak webView] in
                if let webView { self?.restoreScroll(webView, attempt: attempt + 1) }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { return decisionHandler(.cancel) }
            switch url.scheme?.lowercased() {
            case "about":
                decisionHandler(.allow)
            case EntryLink.scheme:
                decisionHandler(.cancel)
                if url.host == "tag" {
                    if let tag = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "name" })?.value { parent?.onTag?(tag) }
                    return
                }
                guard let file = EntryLink.file(fromActionLink: url.absoluteString) else { return }
                switch EntryLink.Action(rawValue: url.host ?? "") {
                case .open: parent?.onOpen?(file)
                case .edit: parent?.onEdit?(file)
                case .quicklook: QuickLookPresenter.shared.show(file, among: Self.mediaFiles(in: lastHTML ?? ""))
                case nil: break
                }
            case "http", "https", "mailto":
                decisionHandler(.cancel)
                if action.navigationType == .linkActivated { UIApplication.shared.open(url) }
            default:
                decisionHandler(.cancel)
            }
        }

        /// Every photo/video on the page, in order, so Quick Look can swipe through them.
        static func mediaFiles(in html: String) -> [URL] {
            let pattern = #"href="(oj-action://quicklook\?[^"]+)""#
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            let ns = html as NSString
            var seen = Set<URL>()
            return re.matches(in: html, range: NSRange(location: 0, length: ns.length)).compactMap { m in
                let href = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "&amp;", with: "&")
                guard let file = EntryLink.file(fromActionLink: href), seen.insert(file).inserted else { return nil }
                return file
            }
        }
    }
}

/// Shows photos and videos full screen with Quick Look (the original files).
final class QuickLookPresenter: NSObject, QLPreviewControllerDataSource {
    static let shared = QuickLookPresenter()
    private var items: [URL] = []

    func show(_ file: URL, among files: [URL]) {
        guard MediaCache.isLocal(file) else { return download(file, thenShowAmong: files) }
        items = files.contains(file) ? files : [file]
        let controller = QLPreviewController()
        controller.dataSource = self
        controller.currentPreviewItemIndex = items.firstIndex(of: file) ?? 0
        UIApplication.shared.topViewController?.present(controller, animated: true)
    }

    /// The original is only in the cloud (iCloud, Dropbox…): fetch it first,
    /// with a way to give up, then show it.
    private func download(_ file: URL, thenShowAmong files: [URL]) {
        let coordinator = NSFileCoordinator()
        var cancelled = false
        let alert = UIAlertController(title: "Downloading…", message: "This file is only in the cloud.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
            cancelled = true
            coordinator.cancel()
        })
        UIApplication.shared.topViewController?.present(alert, animated: true)
        Task.detached(priority: .userInitiated) {
            var error: NSError?
            coordinator.coordinate(readingItemAt: file, options: [], error: &error) { _ in }
            let failed = error != nil
            await MainActor.run {
                guard !cancelled else { return }
                alert.dismiss(animated: true) {
                    if failed || !MediaCache.isLocal(file) {
                        AlertCenter.show("Couldn't download “\(file.lastPathComponent)”. Check your connection and try again.")
                    } else {
                        self.show(file, among: files)
                    }
                }
            }
        }
    }

    nonisolated func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
        MainActor.assumeIsolated { items.count }
    }

    nonisolated func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
        MainActor.assumeIsolated { items[index] as NSURL }
    }
}

extension UIApplication {
    /// The view controller to present Quick Look and other sheets from.
    var topViewController: UIViewController? {
        let scene = connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? connectedScenes.first as? UIWindowScene
        var top = scene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
