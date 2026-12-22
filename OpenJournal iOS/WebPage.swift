import SwiftUI
import WebKit
import QuickLook

/// A WKWebView showing a rendered page (the feed or one post). Links inside it
/// (`oj-action://…`) open, edit, archive, restore or delete entries, show a tag,
/// or open a photo in Quick Look; http(s) links open in Safari; anything else is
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
    var onArchive: ((URL) -> Void)? = nil
    var onRestore: ((URL) -> Void)? = nil
    var onDelete: ((URL) -> Void)? = nil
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
        c.pendingScrollY = keepScroll ? view.scrollView.contentOffset.y : 0
        view.loadHTMLString(html, baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let files = LocalFileSchemeHandler()
        var parent: WebPage?
        var lastHTML: String?
        var lastScrollKey: AnyHashable?
        var pendingScrollY: CGFloat = 0

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent?.onLoaded?()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent?.onLoaded?()
            guard pendingScrollY > 0 else { return }
            let y = pendingScrollY
            pendingScrollY = 0
            // Twice: once now, once after the photos have had a moment to load.
            webView.scrollView.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                let maxY = max(0, webView.scrollView.contentSize.height - webView.scrollView.bounds.height)
                webView.scrollView.setContentOffset(CGPoint(x: 0, y: min(y, maxY)), animated: false)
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
                case .archive: parent?.onArchive?(file)
                case .restore: parent?.onRestore?(file)
                case .delete: parent?.onDelete?(file)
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
        let alert = UIAlertController(title: "Downloading…", message: "This photo or video is only in the cloud.",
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
