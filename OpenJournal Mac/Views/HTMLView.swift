import SwiftUI
import WebKit
import Quartz

/// A WKWebView showing a full HTML page. `oj-action://open|edit|quicklook?path=…`
/// links call `onOpen` / `onEdit` or open Quick Look; http(s) links open in the default
/// browser; everything else is blocked.
struct HTMLView: NSViewRepresentable {
    var html: String
    var root: URL?
    /// When this changes the view scrolls to the top; otherwise scroll position
    /// is kept across reloads (e.g. when a partner's entry syncs in).
    var scrollKey: AnyHashable = 0
    var onEdit: ((URL) -> Void)? = nil
    /// Whether an entry may be edited; the right-click menu leaves Edit out if not.
    var canEdit: (URL) -> Bool = { _ in true }
    var onOpen: ((URL) -> Void)? = nil
    var onTag: ((String) -> Void)? = nil
    /// Where to scroll on the first load (e.g. returning to the feed).
    var initialScrollY: Double = 0
    /// Called with the scroll position when this view is removed.
    var onLeave: ((Double) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(context.coordinator.files, forURLScheme: LocalFileSchemeHandler.scheme)
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = EntryWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.coordinator = context.coordinator
        context.coordinator.watch(view)
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let c = context.coordinator
        c.onEdit = onEdit
        c.canEdit = canEdit
        c.onOpen = onOpen
        c.onTag = onTag
        c.onLeave = onLeave
        c.files.root = root
        guard html != c.lastHTML else { return }
        if c.lastHTML == nil {                       // first load: maybe restore a saved position
            c.lastHTML = html
            c.lastScrollKey = scrollKey
            c.pendingScrollY = initialScrollY
            view.loadHTMLString(html, baseURL: nil)
            return
        }
        let keepScroll = scrollKey == c.lastScrollKey
        c.lastHTML = html
        c.lastScrollKey = scrollKey
        if !keepScroll { c.leftAtY = 0 }
        if c.pageLost {
            c.redraw()
        } else if keepScroll {
            // JS is disabled for page content but still available to the app.
            view.evaluateJavaScript("window.scrollY") { y, _ in
                c.pendingScrollY = (y as? Double) ?? 0
                view.loadHTMLString(html, baseURL: nil)
            }
        } else {
            c.pendingScrollY = 0
            view.loadHTMLString(html, baseURL: nil)
        }
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        guard let onLeave = coordinator.onLeave else { return }
        view.evaluateJavaScript("window.scrollY") { y, _ in onLeave((y as? Double) ?? 0) }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let files = LocalFileSchemeHandler()
        var onEdit: ((URL) -> Void)?
        var canEdit: (URL) -> Bool = { _ in true }
        var onOpen: ((URL) -> Void)?
        var onTag: ((String) -> Void)?
        var lastHTML: String?
        var lastScrollKey: AnyHashable?
        var pendingScrollY: Double = 0
        var onLeave: ((Double) -> Void)?

        // MARK: Pages macOS has dropped

        private weak var view: WKWebView?
        /// The page was lost and has yet to be drawn again.
        fileprivate private(set) var pageLost = false
        private var lastRedraw = Date.distantPast
        /// Where the page was scrolled to when the app was left (WebKit forgets).
        fileprivate var leftAtY: Double = 0

        func watch(_ view: WKWebView) {
            self.view = view
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(appLeft),
                               name: NSApplication.willResignActiveNotification, object: nil)
            center.addObserver(self, selector: #selector(appReturned),
                               name: NSApplication.didBecomeActiveNotification, object: nil)
        }

        /// The process that draws the page can be ended to free memory. WebKit can't
        /// reload a page made from a string, so it would stay blank: draw it again.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            pageLost = true
            // Lost while in use, not while away: that place is out of date.
            if NSApp.isActive { leftAtY = 0 }
            // Lost again straight away: wait for the next return rather than loop.
            guard Date().timeIntervalSince(lastRedraw) > 5 else { return }
            redraw()
        }

        @objc private func appLeft() {
            guard !pageLost else { return }
            view?.evaluateJavaScript("window.scrollY") { [weak self] y, _ in
                if let y = y as? Double { self?.leftAtY = y }
            }
        }

        @objc private func appReturned() {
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

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard pendingScrollY > 0 else { return }
            restoreScroll(webView, to: pendingScrollY, attempt: 0)
        }

        /// Scrolls now, then again until every image has loaded (they change the
        /// page height), giving up after ~3 s. Stops early if the user scrolls.
        private func restoreScroll(_ webView: WKWebView, to y: Double, attempt: Int) {
            // Returns where the page actually landed (it may be short of `y` until
            // images load), or -1 once everything has loaded.
            let js = """
            (function(){window.scrollTo(0,\(y));
            var done=document.readyState==='complete'&&Array.from(document.images).every(function(i){return i.complete});
            return done ? -1 : window.scrollY})()
            """
            webView.evaluateJavaScript(js) { [weak self, weak webView] landed, _ in
                guard let self, let webView, let landed = (landed as? NSNumber)?.doubleValue,
                      landed >= 0, attempt < 30 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    // Don't fight the user: stop if they've scrolled since we did.
                    webView.evaluateJavaScript("window.scrollY") { now, _ in
                        guard let now = (now as? NSNumber)?.doubleValue, abs(now - landed) < 2 else { return }
                        self.restoreScroll(webView, to: y, attempt: attempt + 1)
                    }
                }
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
                        .queryItems?.first(where: { $0.name == "name" })?.value { onTag?(tag) }
                    return
                }
                guard let file = EntryLink.file(fromActionLink: url.absoluteString) else { return }
                switch EntryLink.Action(rawValue: url.host ?? "") {
                case .edit: onEdit?(file)
                case .open: onOpen?(file)
                case .quicklook: (webView as? EntryWebView)?.quickLook(file, page: lastHTML ?? "")
                case nil: break
                }
            case "http", "https", "mailto":
                decisionHandler(.cancel)
                if action.navigationType == .linkActivated { NSWorkspace.shared.open(url) }
            default:
                decisionHandler(.cancel)
            }
        }
    }
}

/// Right-clicking an entry title in the feed shows Edit / Reveal in Finder;
/// right-clicking a photo, video or audio file adds Reveal in Finder to WebKit's menu;
/// everywhere else keeps WebKit's standard menu (Copy, Look Up, …).
final class EntryWebView: WKWebView {
    weak var coordinator: HTMLView.Coordinator?
    /// What Quick Look shows (see the Quick Look extension below).
    var previewItems: [URL] = []
    var previewStartIndex = 0

    override func mouseDown(with event: NSEvent) {
        // Control-click is a right-click on the Mac.
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event) } else { super.mouseDown(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) {
        // Ask the page what's under the pointer: an entry title or a photo/video.
        // Page scripts are disabled, but the app can still evaluate its own.
        let p = convert(event.locationInWindow, from: nil)
        let y = isFlipped ? p.y : bounds.height - p.y
        let js = "(function(){var e=document.elementFromPoint(\(p.x),\(y));if(!e)return null;"
            + "var a=e.closest('article header h2 a');if(a)return 'title:'+a.getAttribute('href');"
            + "var m=e.closest('img,video');if(m)return 'media:'+(m.currentSrc||m.getAttribute('src')||'');"
            + "var s=e.closest('a.audio');if(s)return 'audio:'+s.getAttribute('href');"
            + "return null})()"
        evaluateJavaScript(js) { [weak self] result, _ in
            guard let self else { return }
            let hit = result as? String ?? ""
            if hit.hasPrefix("title:"), let file = EntryLink.file(fromActionLink: String(hit.dropFirst(6))) {
                NSMenu.popUpContextMenu(self.entryMenu(for: file), with: event, for: self)
                return
            }
            if hit.hasPrefix("media:"), let url = URL(string: String(hit.dropFirst(6))),
               let root = self.coordinator?.files.root,
               let file = LocalFileSchemeHandler.file(for: url, root: root) {
                self.mediaFileForMenu = file     // added to WebKit's menu in willOpenMenu
            }
            if hit.hasPrefix("audio:") { self.mediaFileForMenu = EntryLink.file(fromActionLink: String(hit.dropFirst(6))) }
            self.standardRightMouseDown(event)
        }
    }

    /// The photo/video right-clicked, while WebKit's menu for it is open.
    private var mediaFileForMenu: URL?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let file = mediaFileForMenu else { return }
        let reveal = NSMenuItem(title: "Reveal in Finder", action: #selector(revealEntry(_:)), keyEquivalent: "")
        reveal.target = self
        reveal.representedObject = file
        menu.insertItem(reveal, at: 0)
        if menu.items.count > 1 { menu.insertItem(.separator(), at: 1) }
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        mediaFileForMenu = nil
    }

    /// WebKit's own context menu (Swift can't call `super` from the closure above).
    private func standardRightMouseDown(_ event: NSEvent) {
        super.rightMouseDown(with: event)
    }

    private func entryMenu(for file: URL) -> NSMenu {
        let menu = NSMenu()
        let edit = NSMenuItem(title: "Edit", action: #selector(editEntry(_:)), keyEquivalent: "")
        let reveal = NSMenuItem(title: "Reveal in Finder", action: #selector(revealEntry(_:)), keyEquivalent: "")
        let canEdit = coordinator?.canEdit(file) ?? true
        for item in canEdit ? [edit, reveal] : [reveal] {
            item.target = self
            item.representedObject = file
            menu.addItem(item)
        }
        return menu
    }

    @objc private func editEntry(_ sender: NSMenuItem) {
        guard let file = sender.representedObject as? URL else { return }
        coordinator?.onEdit?(file)
    }

    @objc private func revealEntry(_ sender: NSMenuItem) {
        guard let file = sender.representedObject as? URL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }
}

// MARK: Quick Look

extension EntryWebView: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    /// Opens `file` in Quick Look; the arrow keys step through every photo and
    /// video on the current page, in page order.
    func quickLook(_ file: URL, page html: String) {
        let all = Self.quickLookFiles(in: html)
        previewItems = all.contains(file) ? all : [file]
        previewStartIndex = previewItems.firstIndex(of: file) ?? 0
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible, panel.dataSource === self {
            panel.reloadData()
            panel.currentPreviewItemIndex = previewStartIndex
        } else {
            panel.makeKeyAndOrderFront(nil)   // asks the responder chain → beginPreviewPanelControl
        }
    }

    /// The `oj-action://quicklook` links in a rendered page, in order, de-duplicated.
    static func quickLookFiles(in html: String) -> [URL] {
        let prefix = "href=\"\(EntryLink.scheme)://\(EntryLink.Action.quicklook.rawValue)"
        var files: [URL] = []
        var rest = html[...]
        while let start = rest.range(of: prefix) {
            let afterHref = rest[rest.index(start.lowerBound, offsetBy: 6)...]   // skip `href="`
            guard let end = afterHref.firstIndex(of: "\"") else { break }
            let href = String(afterHref[..<end]).replacingOccurrences(of: "&amp;", with: "&")
            if let file = EntryLink.file(fromActionLink: href), !files.contains(file) { files.append(file) }
            rest = afterHref[end...]
        }
        return files
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { !previewItems.isEmpty }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.currentPreviewItemIndex = previewStartIndex
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { previewItems.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { previewItems.indices.contains(index) ? previewItems[index] as NSURL : nil }
    }
}
