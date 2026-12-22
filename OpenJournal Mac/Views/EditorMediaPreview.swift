import AppKit
import Quartz

/// Photo, video and audio links in the Markdown editor (`![](IMG_1234.jpg)`):
/// hovering one highlights it, shows a zoom cursor and, after a moment, a small
/// preview of the picture (audio has none); clicking opens it in Quick Look.
extension ImageTextView: QLPreviewPanelDataSource, QLPreviewPanelDelegate {

    static let zoomCursor: NSCursor = {
        if #available(macOS 15.0, *) { return NSCursor.zoomIn }
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        let image = NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) ?? NSImage()
        return NSCursor(image: image, hotSpot: NSPoint(x: 6, y: 6))
    }()

    /// A zoom cursor over a photo or video link, a pointing hand over audio.
    var mediaCursor: NSCursor {
        hoveredMedia.map { MediaTypes.isAudio($0.file) } == true ? .pointingHand : Self.zoomCursor
    }

    /// `![alt](src)` or `![alt](<src with spaces> "title")`; group 1 is the source.
    private static let mediaLink = try! NSRegularExpression(
        pattern: #"!\[[^\]\n]*\]\(\s*(<[^>\n]+>|[^)\s]+)(?:\s+"[^"\n]*")?\s*\)"#)

    // MARK: Hover

    func updateMediaHover(at point: NSPoint) {
        let found = mediaLink(at: point)
        if found?.range == hoveredMedia?.range {
            if found != nil { mediaCursor.set() }
            return
        }
        clearMediaHover()
        guard let found, let layoutManager else { return }
        hoveredMedia = found
        layoutManager.addTemporaryAttribute(.backgroundColor,
                                            value: NSColor.controlAccentColor.withAlphaComponent(0.15),
                                            forCharacterRange: found.range)
        mediaCursor.set()
        scheduleMediaPopover(for: found)
    }

    func clearMediaHover() {
        mediaPopoverTask?.cancel()
        mediaPopoverTask = nil
        mediaPopover?.close()
        mediaPopover = nil
        guard let hovered = hoveredMedia else { return }
        hoveredMedia = nil
        let length = (string as NSString).length
        let range = NSIntersectionRange(hovered.range, NSRange(location: 0, length: length))
        layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
        NSCursor.iBeam.set()
    }

    /// The photo/video link under `point` (view coordinates), if its file exists.
    private func mediaLink(at point: NSPoint) -> (range: NSRange, file: URL)? {
        guard let layoutManager, let textContainer, !string.isEmpty else { return nil }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let glyph = layoutManager.glyphIndex(for: p, in: textContainer, fractionOfDistanceThroughGlyph: &fraction)
        let glyphRect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        guard glyphRect.contains(p) else { return nil }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: index, length: 0))
        for m in Self.mediaLink.matches(in: string, range: line) where NSLocationInRange(index, m.range) {
            guard let file = mediaFile(ns.substring(with: m.range(at: 1))) else { return nil }
            return (m.range, file)
        }
        return nil
    }

    /// Resolves a link's source the way the feed does (relative to the entry).
    private func mediaFile(_ rawSource: String) -> URL? {
        var src = rawSource
        if src.hasPrefix("<"), src.hasSuffix(">") { src = String(src.dropFirst().dropLast()) }
        let lower = src.lowercased()
        if lower.hasPrefix("http:") || lower.hasPrefix("https:") || lower.hasPrefix("data:") { return nil }
        let decoded = src.removingPercentEncoding ?? src
        let file: URL?
        if lower.hasPrefix("file://") { file = URL(string: src) }
        else if decoded.hasPrefix("/") { file = URL(fileURLWithPath: decoded) }
        else { file = mediaBaseDir?.appending(path: decoded) }
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return nil }
        return file.standardizedFileURL
    }

    // MARK: Preview popover

    /// After a short pause on the link, shows the picture (a video's first frame)
    /// in a small popover under it. Loading happens off the main thread.
    private func scheduleMediaPopover(for media: (range: NSRange, file: URL)) {
        guard !MediaTypes.isAudio(media.file) else { return }
        mediaPopoverTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let file = media.file
            let data = try? await Task.detached(priority: .userInitiated) {
                try await MediaCache.displayData(for: file).0
            }.value
            guard !Task.isCancelled, let self, self.hoveredMedia?.range == media.range,
                  let data, let image = NSImage(data: data) else { return }
            self.showMediaPopover(image, isVideo: MediaCache.isVideo(file), for: media.range)
        }
    }

    private func showMediaPopover(_ image: NSImage, isVideo: Bool, for range: NSRange) {
        guard let layoutManager, let textContainer, image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(320 / image.size.width, 240 / image.size.height, 1)
        let size = NSSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())

        let imageView = NSImageView(frame: NSRect(origin: .zero, size: size))
        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 6
        imageView.layer?.masksToBounds = true
        let container = NSView(frame: NSRect(x: 0, y: 0, width: size.width + 16, height: size.height + 16))
        imageView.frame.origin = NSPoint(x: 8, y: 8)
        container.addSubview(imageView)
        if isVideo {
            let play = NSImageView(image: NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: "Video")!)
            play.symbolConfiguration = .init(pointSize: 36, weight: .regular)
            play.contentTintColor = .white
            play.frame = NSRect(x: (container.frame.width - 44) / 2, y: (container.frame.height - 44) / 2, width: 44, height: 44)
            container.addSubview(play)
        }

        let controller = NSViewController()
        controller.view = container
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.contentSize = container.frame.size
        popover.behavior = .applicationDefined
        popover.animates = false

        // Anchor to the link's first line.
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var lineRect = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let linkRect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        lineRect = NSRect(x: linkRect.minX, y: lineRect.minY, width: min(linkRect.width, lineRect.maxX - linkRect.minX), height: lineRect.height)
        let anchor = lineRect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        popover.show(relativeTo: anchor, of: self, preferredEdge: .maxY)   // below (flipped view)
        mediaPopover = popover
    }

    // MARK: Quick Look

    /// Opens `file` in Quick Look; the arrow keys step through the entry's other
    /// photos and videos, in order.
    func quickLook(_ file: URL) {
        mediaPopover?.close()
        mediaPopover = nil
        var files: [URL] = []
        let ns = string as NSString
        for m in Self.mediaLink.matches(in: string, range: NSRange(location: 0, length: ns.length)) {
            if let f = mediaFile(ns.substring(with: m.range(at: 1))), !files.contains(f) { files.append(f) }
        }
        previewItems = files.contains(file) ? files : [file]
        previewStartIndex = previewItems.firstIndex(of: file) ?? 0
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible, panel.dataSource === self {
            panel.reloadData()
            panel.currentPreviewItemIndex = previewStartIndex
        } else {
            panel.makeKeyAndOrderFront(nil)   // asks the responder chain → beginPreviewPanelControl
        }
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
