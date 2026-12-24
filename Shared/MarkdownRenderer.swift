import Foundation
import Markdown
import UniformTypeIdentifiers

/// Markdown → HTML for the feed and the editor preview.
///
/// Relative image paths are rewritten to `ojfile://root/<path inside journal>`,
/// which `LocalFileSchemeHandler` serves from the journal folder only. The page's
/// Content-Security-Policy blocks every other source, so rendering never touches
/// the network.
@MainActor
final class MarkdownRenderer {
    static let shared = MarkdownRenderer()
    private var cache: [URL: (source: String, html: String)] = [:]

    /// Renders an entry body; cached per file until its text changes.
    func html(for entry: Entry, root: URL) -> String {
        if let c = cache[entry.url], c.source == entry.body { return c.html }
        let html = Self.render(entry.body, baseDir: entry.directory, root: root)
        cache[entry.url] = (entry.body, html)
        return html
    }

    nonisolated static func render(_ markdown: String, baseDir: URL, root: URL) -> String {
        let doc = Document(parsing: markdown)
        var rewriter = ImageSourceRewriter(baseDir: baseDir, root: root)
        let rewritten = rewriter.visit(doc) ?? doc
        return HTMLFormatter.format(rewritten)
    }

    // MARK: Page template

    nonisolated static func page(body: String, font: PostFont = .sans) -> String {
        """
        <!doctype html>
        <html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src \(LocalFileSchemeHandler.scheme): data:; style-src 'unsafe-inline'">
        <style>\(css)</style></head>
        <body class="font-\(font.rawValue)">\(body)</body></html>
        """
    }

    nonisolated static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// The widest a post's text gets, in points. The Mac editor uses it too.
    #if os(macOS)
    nonisolated static let columnWidth = 600
    /// The tallest a photo or video gets; taller ones shrink, keeping their shape.
    nonisolated static let maxMediaHeight: Int? = 600
    #else
    nonisolated static let columnWidth = 640
    nonisolated static let maxMediaHeight: Int? = nil
    #endif

    /// The width and height a photo or video is laid out with, and whether it was
    /// made smaller to fit `maxMediaHeight` (it then gets a line of its own).
    nonisolated static func mediaBox(_ size: CGSize) -> (width: Int, height: Int, shrunk: Bool) {
        guard let maxHeight = maxMediaHeight, size.height > CGFloat(maxHeight) else {
            return (Int(size.width), Int(size.height), false)
        }
        let width = (size.width * CGFloat(maxHeight) / size.height).rounded()
        return (max(Int(width), 1), maxHeight, true)
    }

    nonisolated static let css = """
    :root { color-scheme: light dark; --fg:#1d1d1f; --muted:#6e6e73; --bg:#ffffff; --card:#ffffff;
            --rule:#e5e5ea; --accent:#0a66d8; --warn-bg:#fff4d6; --warn-fg:#7a5200; --chip:#f0f0f3; }
    @media (prefers-color-scheme: dark) {
      :root { --fg:#f5f5f7; --muted:#a1a1a6; --bg:#1e1e1e; --card:#1e1e1e; --rule:#3a3a3c;
              --accent:#4c9cff; --warn-bg:#4a3a10; --warn-fg:#ffd77a; --chip:#2c2c2e; }
    }
    html { background: var(--bg); }
    body { font: 15px/1.6 -apple-system, "Helvetica Neue", sans-serif; color: var(--fg);
           max-width: \(columnWidth)px; margin: 0 auto; padding: 24px 28px 64px; }
    @media (max-width: 500px) { body { padding: 16px 20px 64px; } }
    html { -webkit-text-size-adjust: 100%; }
    article { padding: 8px 0 32px; border-bottom: 1px dotted var(--rule); margin-bottom: 24px; }
    article:last-child { border-bottom: none; }
    h1, h2, h3, h4, h5, h6 { font-weight: 600; }   /* semibold post titles and headings */
    /* Settings › Post font: New York for titles and text (meta, chips and code keep their fonts). */
    .font-serif header h2, .font-serif .content { font-family: ui-serif, "New York", Georgia, serif; }
    .font-serif .content { font-size: 16px; }
    header h2 { font-size: 24px; line-height: 1.25; margin: 0 0 4px; }
    header h2 a { color: inherit; text-decoration: none; }
    @media (hover: hover) { header h2 a:hover { color: var(--accent); } }
    .meta { color: var(--muted); font-size: 13px; display: flex; flex-wrap: wrap; gap: 6px 10px; align-items: center; }
    .chip { background: var(--chip); border-radius: 10px; padding: 1px 8px; font-size: 11.5px;
            font-family: ui-monospace, "SF Mono", SFMono-Regular, Menlo, monospace; }   /* tags: SF Mono */
    a.chip { color: inherit; text-decoration: none; }
    a.chip:hover { background: var(--rule); color: var(--fg); }
    .warn { background: var(--warn-bg); color: var(--warn-fg); border-radius: 6px; padding: 2px 8px; font-size: 12px; }
    .meta .tags { flex-basis: 100%; display: flex; flex-wrap: wrap; gap: 6px; }
    /* Touch screens: hover would stick after a tap. */
    @media (hover: none) {
      a.chip:hover { background: var(--chip); color: inherit; }
    }
    .content { margin-top: 12px; overflow-wrap: anywhere; }
    img { max-width: 100%; height: auto; max-height: \(maxMediaHeight.map { "\($0)px" } ?? "none");
          object-fit: contain; object-position: left top; border-radius: 6px; }
    /* iPhone HDR photos would otherwise glow brighter than the page's white. */
    html, img { dynamic-range-limit: standard; }
    a.media { display: inline-block; position: relative; max-width: 100%; cursor: zoom-in; vertical-align: top; }
    a.media.shrunk { display: block; width: fit-content; }   /* narrow ones stack along the text's left edge */
    a.media img { display: block; background: rgba(128,128,128,.14); }   /* shows while a photo loads or downloads */
    a.media.video img { background: #000; margin: 8px 0; }
    a.media .play { position: absolute; inset: 0; margin: auto; width: 54px; height: 54px; border-radius: 50%;
                    background: rgba(0,0,0,.55); color: #fff; font-size: 22px; line-height: 54px; text-align: center;
                    padding-left: 4px; box-sizing: border-box; pointer-events: none; }
    a.media:hover .play { background: rgba(0,0,0,.7); }
    a.audio { display: flex; align-items: center; gap: 10px; box-sizing: border-box; width: 360px; max-width: 100%;
              margin: 8px 0; padding: 10px 12px; border-radius: 8px; background: var(--chip); color: var(--fg);
              font: 13px/1.4 -apple-system, "Helvetica Neue", sans-serif; text-decoration: none; cursor: pointer; }
    a.audio svg { flex: none; width: 28px; height: 28px; color: var(--accent); }
    a.audio span { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    @media (hover: hover) { a.audio:hover { background: var(--rule); } }
    pre { background: var(--chip); padding: 10px 12px; border-radius: 6px; overflow-x: auto; }
    code { font: 13px ui-monospace, Menlo, monospace; }
    /* swift-markdown wraps every list item's text in <p>; keep it on the marker's line. */
    ul, ol { padding-left: 1.6em; margin: 0.5em 0; }
    li { margin: 0.15em 0; }
    li > ul, li > ol { margin: 0.15em 0; }
    li > p { margin: 0.4em 0; }
    li > p:first-child, li > input[type=checkbox] + p { display: inline; margin: 0; }
    /* Task lists: the checkbox replaces the bullet. */
    li:has(> input[type=checkbox]) { list-style: none; margin-left: -1.4em; }
    li > input[type=checkbox] { margin: 0 0.45em 0 0; vertical-align: -1px; }
    blockquote { margin: 0; padding-left: 14px; border-left: 3px solid var(--rule); color: var(--muted); }
    a { color: var(--accent); }
    table { border-collapse: collapse; } td, th { border: 1px solid var(--rule); padding: 4px 8px; }
    .draft { color: var(--muted); font-style: italic; }
    .empty { color: var(--muted); text-align: center; margin-top: 80px; }
    .more { color: var(--muted); font-size: 13px; margin: 8px 0 0; }   /* "Showing the latest N of M…" */
    """
}

/// Rewrites relative image sources to the local-file scheme.
nonisolated private struct ImageSourceRewriter: MarkupRewriter {
    let baseDir: URL
    let root: URL

    /// Local photos and videos become links that open in Quick Look. A video
    /// (`![](clip.mov)`, as in Obsidian) shows as a still frame with a play badge,
    /// and audio (`![](memo.m4a)`) as a play button with its name.
    /// Anything else (e.g. remote images, which the page's CSP blocks) is left as is.
    ///
    /// Pages show a smaller cached copy (`MediaCache`), loaded only as it nears the
    /// screen, with its size reserved up front so the page doesn't jump.
    mutating func visitImage(_ image: Image) -> Markup? {
        guard let src = image.source, let file = localFile(src),
              let display = LocalFileSchemeHandler.url(for: file, root: root) else { return image }
        let esc = MarkdownRenderer.escape
        let link = esc(EntryLink.actionLink(.quicklook, for: file))
        if MediaTypes.isAudio(file) {
            // Nothing is read from the file, so one in the cloud isn't downloaded until it's played.
            let name = image.plainText.isEmpty ? file.lastPathComponent : image.plainText
            return InlineHTML("<a class=\"audio\" href=\"\(link)\" title=\"Play in Quick Look\">"
                + Self.playIcon + "<span>\(esc(name))</span></a>")
        }
        let isVideo = Self.isVideo(src)
        // Real size if known; else a 16:9 (video) or 4:3 (photo) box, so a photo that
        // isn't on this device yet still takes its place and only loads near the
        // screen. The real ratio takes over once it loads.
        let size = MediaCache.displaySize(of: file)
            ?? (isVideo ? CGSize(width: 1600, height: 900) : CGSize(width: 1600, height: 1200))
        let box = MarkdownRenderer.mediaBox(size)
        let dims = " width=\"\(box.width)\" height=\"\(box.height)\""
        let shrunk = box.shrunk ? " shrunk" : ""
        let img = "<img src=\"\(esc(display.absoluteString))\"\(dims) loading=\"lazy\" decoding=\"async\""
        if isVideo {
            return InlineHTML("<a class=\"media video\(shrunk)\" href=\"\(link)\" title=\"Open in Quick Look\">"
                + img + " alt=\"Video\"><span class=\"play\" aria-hidden=\"true\">▶</span></a>")
        }
        let alt = esc(image.plainText)
        let title = image.title.map { " title=\"\(esc($0))\"" } ?? ""
        return InlineHTML("<a class=\"media\(shrunk)\" href=\"\(link)\">" + img + " alt=\"\(alt)\"\(title)></a>")
    }

    private static let playIcon = #"<svg viewBox="0 0 28 28" aria-hidden="true"><circle cx="14" cy="14" r="14" fill="currentColor"/>"#
        + #"<path d="M11 8.8v10.4a.6.6 0 0 0 .9.5l8.4-5.2a.6.6 0 0 0 0-1l-8.4-5.2a.6.6 0 0 0-.9.5Z" fill="white"/></svg>"#

    static func isVideo(_ src: String) -> Bool {
        let path = src.split(separator: "?").first.map(String.init) ?? src
        let ext = (path.removingPercentEncoding ?? path).split(separator: ".").last.map(String.init) ?? ""
        return UTType(filenameExtension: ext)?.conforms(to: .movie) ?? false
    }

    /// The file a link points at, or nil for remote / data: links.
    func localFile(_ src: String) -> URL? {
        let lower = src.lowercased()
        if lower.hasPrefix("http:") || lower.hasPrefix("https:") || lower.hasPrefix("data:") { return nil }
        let decoded = src.removingPercentEncoding ?? src
        if lower.hasPrefix("file://") { return URL(string: src) }
        if decoded.hasPrefix("/") { return URL(fileURLWithPath: decoded) }
        return baseDir.appending(path: decoded)
    }
}

extension MarkdownRenderer {
    /// Relative photo/video/audio links in an entry (`![](IMG_1.jpg)`, `![](<a b.mov>)`),
    /// as written in the Markdown. Remote, data: and absolute links are skipped.
    nonisolated static func localMediaSources(in markdown: String) -> [String] {
        var walker = LocalMediaCollector()
        walker.visit(Document(parsing: markdown))
        return walker.sources
    }
}

nonisolated private struct LocalMediaCollector: MarkupWalker {
    var sources: [String] = []

    mutating func visitImage(_ image: Image) {
        guard let src = image.source, !src.isEmpty else { return }
        let lower = src.lowercased()
        let isRemoteOrAbsolute = lower.hasPrefix("http:") || lower.hasPrefix("https:") || lower.hasPrefix("data:")
            || lower.hasPrefix("file:") || src.hasPrefix("/")
        if !isRemoteOrAbsolute && !sources.contains(src) { sources.append(src) }
    }
}
