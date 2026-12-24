import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum DroppedMedia {
    case file(URL)
    case data(Data, ext: String)
}

/// Lets SwiftUI insert Markdown at the editor's cursor (e.g. after the Photos
/// picker returns, which happens asynchronously).
@MainActor
final class EditorTextController {
    weak var textView: ImageTextView?
    /// Cursor position remembered when the Photos picker was opened.
    private var pendingRange: NSRange?

    /// `afterCurrentLine`: if the caret's line has text, insert on the line below it
    /// instead of splitting the line at the cursor (used by the gutter "+").
    func rememberInsertionPoint(afterCurrentLine: Bool = false) {
        guard let tv = textView else { return }
        pendingRange = MarkdownFormatting.insertionPoint(in: tv.string, selection: tv.selectedRange(),
                                                         afterCurrentLine: afterCurrentLine)
    }

    func insertMediaLinks(_ names: [String]) {
        guard let tv = textView, !names.isEmpty else { return }
        let range = pendingRange ?? tv.selectedRange()
        pendingRange = nil
        tv.window?.makeFirstResponder(tv)
        tv.insertMediaLinks(names, at: range)
    }

    // MARK: Formatting (toolbar). Each change is one undo step; see MarkdownFormatting.

    /// Bold, italic, strikethrough or code around the selection or the word at the caret.
    func toggleWrap(_ marker: String) {
        guard let tv = textView else { return }
        let sel = tv.selectedRange()
        let word = sel.length == 0 ? tv.selectionRange(forProposedRange: sel, granularity: .selectByWord) : nil
        apply(MarkdownFormatting.toggleWrap(marker, in: tv.string, selection: sel, word: word))
    }

    func setHeading(_ level: Int) {
        guard let tv = textView else { return }
        apply(MarkdownFormatting.setHeading(level, in: tv.string, selection: tv.selectedRange()))
    }

    func toggleList(numbered: Bool) {
        guard let tv = textView else { return }
        apply(MarkdownFormatting.toggleList(numbered: numbered, in: tv.string, selection: tv.selectedRange()))
    }

    func toggleLink() {
        guard let tv = textView else { return }
        apply(MarkdownFormatting.toggleLink(in: tv.string, selection: tv.selectedRange()))
    }

    func toggleQuote() {
        guard let tv = textView else { return }
        apply(MarkdownFormatting.toggleQuote(in: tv.string, selection: tv.selectedRange()))
    }

    private func apply(_ edit: TextEdit) {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
        guard tv.shouldChangeText(in: edit.range, replacementString: edit.text) else { return }
        tv.replaceCharacters(in: edit.range, with: edit.text)
        tv.didChangeText()               // updates the binding and registers undo
        tv.setSelectedRange(edit.select)
        tv.scrollRangeToVisible(edit.select)
    }
}

/// Plain-text Markdown editor (NSTextView) that accepts dropped or pasted photos
/// and videos, and shows a small "add photos" button at the cursor on empty lines.
struct MarkdownTextView: NSViewRepresentable {
    @Binding var text: String
    var controller: EditorTextController
    /// Copies media into the entry folder and returns the filenames to link.
    var importMedia: ([DroppedMedia]) -> [String]
    /// Called by the caret button.
    var onAddFromPhotos: () -> Void
    /// The entry's folder, for finding the photos/videos its links point to.
    var baseDir: URL?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = ImageTextView.scrollableTextView()
        let tv = scroll.documentView as! ImageTextView
        tv.delegate = context.coordinator
        tv.onMedia = { [weak coordinator = context.coordinator] media in
            coordinator?.parent.importMedia(media) ?? []
        }
        tv.onCaretButton = { [weak coordinator = context.coordinator] in
            guard let coordinator else { return }
            coordinator.parent.controller.rememberInsertionPoint(afterCurrentLine: true)
            coordinator.parent.onAddFromPhotos()
        }
        tv.font = ImageTextView.editorFont
        tv.backgroundColor = .page
        tv.defaultParagraphStyle = ImageTextView.paragraphStyle
        tv.typingAttributes[.paragraphStyle] = ImageTextView.paragraphStyle
        tv.mediaBaseDir = baseDir
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        // Wider inset leaves a left gutter for the add-media "+" icon.
        tv.textContainerInset = NSSize(width: ImageTextView.sideMargin, height: 40)   // 40 pt under the header, like the title above; width centred in setFrameSize
        tv.string = text
        tv.highlightSyntax()
        controller.textView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        let tv = scroll.documentView as! ImageTextView
        controller.textView = tv
        tv.mediaBaseDir = baseDir
        if tv.string != text {
            let sel = tv.selectedRange()
            tv.string = text
            tv.highlightSyntax()
            tv.setSelectedRange(NSRange(location: min(sel.location, (text as NSString).length), length: 0))
            tv.needsDisplay = true
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownTextView
        init(_ parent: MarkdownTextView) { self.parent = parent }

        func textDidChange(_ note: Notification) {
            guard let tv = note.object as? NSTextView else { return }
            parent.text = tv.string
        }
    }
}

final class ImageTextView: NSTextView {
    var onMedia: (([DroppedMedia]) -> [String])?
    var onCaretButton: (() -> Void)?

    /// The text sits in a centred column as wide as the feed's (`max-width: 600px`,
    /// 28 px side padding), with the "+" in the margin to its left.
    static let columnWidth = CGFloat(MarkdownRenderer.columnWidth)
    static let sideMargin: CGFloat = 28

    // Photo/video links (see EditorMediaPreview.swift).
    var mediaBaseDir: URL?
    var hoveredMedia: (range: NSRange, file: URL)?
    var mediaPopover: NSPopover?
    var mediaPopoverTask: Task<Void, Never>?
    var previewItems: [URL] = []
    var previewStartIndex = 0

    static let editorFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    /// Lines 24 pt apart.
    static let lineHeight: CGFloat = 24
    static let paragraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        let natural = NSLayoutManager().defaultLineHeight(for: editorFont)
        style.lineSpacing = max(lineHeight - natural, 0)
        return style
    }()

    private lazy var caretButton: NSButton = {
        let b = GutterPlusButton()
        b.target = self
        b.action = #selector(caretButtonClicked)
        b.isHidden = true
        addSubview(b)
        return b
    }()

    override class func scrollableTextView() -> NSScrollView {
        let scroll = NSScrollView()
        let tv = ImageTextView(frame: .zero)
        tv.autoresizingMask = [.width]
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        return scroll
    }

    // MARK: Caret button

    @objc private func caretButtonClicked() { onCaretButton?() }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        scheduleCaretButtonUpdate()
    }

    override func didChangeText() {
        super.didChangeText()
        clearMediaHover()   // link positions may have moved
        highlightSyntax()
        scheduleCaretButtonUpdate()
        if string.count <= 1 { needsDisplay = true }   // show/hide the placeholder
    }

    // MARK: Placeholder

    static let placeholder = "Write something here. Drop, paste, or ⇧⌘I to add photos, videos and audio."

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        let padding = textContainer?.lineFragmentPadding ?? 0
        let origin = textContainerOrigin
        let width = bounds.width - origin.x * 2 - padding * 2
        let rect = NSRect(x: origin.x + padding, y: origin.y, width: max(width, 0), height: bounds.height)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Self.editorFont,
            .foregroundColor: NSColor.placeholderTextColor,
            .paragraphStyle: Self.paragraphStyle,
        ]
        (Self.placeholder as NSString).draw(with: rect, options: [.usesLineFragmentOrigin], attributes: attrs)
    }

    override func becomeFirstResponder() -> Bool {
        defer { scheduleCaretButtonUpdate() }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        defer { scheduleCaretButtonUpdate() }
        return super.resignFirstResponder()
    }

    override func setFrameSize(_ newSize: NSSize) {
        // Centre a column like the feed's: 600 wide, or the width less 28 a side.
        let padding = textContainer?.lineFragmentPadding ?? 0
        let column = min(Self.columnWidth, max(newSize.width - 2 * Self.sideMargin, 120))
        let inset = max((newSize.width - column) / 2 - padding, 0)
        if abs(textContainerInset.width - inset) > 0.5 {
            textContainerInset = NSSize(width: inset, height: textContainerInset.height)
        }
        super.setFrameSize(newSize)
        scheduleCaretButtonUpdate()
    }

    private var caretUpdatePending = false

    /// Positions after layout settles.
    private func scheduleCaretButtonUpdate() {
        guard !caretUpdatePending else { return }
        caretUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            self?.caretUpdatePending = false
            self?.updateCaretButton()
        }
    }

    /// The caret's visual line, in view coordinates (gutter to right edge).
    private var caretLineRect: NSRect?
    /// Typing hides the "+" until the mouse moves again.
    private var mouseMovedSinceTyping = true
    private var mouseTracking: NSTrackingArea?

    /// Recomputes where the caret's line is and whether the "+" should show.
    private func updateCaretButton() {
        let sel = selectedRange()
        guard let window, window.firstResponder === self, sel.length == 0 else {
            caretLineRect = nil
            updateCaretButtonVisibility()
            return
        }
        var actual = NSRange()
        let screenRect = firstRect(forCharacterRange: sel, actualRange: &actual)
        guard screenRect.height > 0 else {
            caretLineRect = nil
            updateCaretButtonVisibility()
            return
        }
        let local = convert(window.convertFromScreen(screenRect), from: nil)
        caretLineRect = NSRect(x: 0, y: local.minY - 2, width: bounds.width, height: local.height + 4)
        let side: CGFloat = 18
        let textLeft = textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0)
        caretButton.frame = NSRect(x: textLeft - side - 6, y: local.midY - side / 2,
                                   width: side, height: side).integral
        updateCaretButtonVisibility()
    }

    /// Visible only while the mouse is over the caret's line (and not mid-typing).
    private func updateCaretButtonVisibility() {
        var show = false
        if mouseMovedSinceTyping, let rect = caretLineRect, let window {
            let mouse = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            show = rect.contains(mouse) && visibleRect.contains(mouse)
        }
        guard show == caretButton.isHidden else { return }
        if show {
            caretButton.alphaValue = 0
            caretButton.isHidden = false
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                self.caretButton.animator().alphaValue = 1
            }
        } else {
            caretButton.isHidden = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let mouseTracking { removeTrackingArea(mouseTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        mouseTracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        mouseMovedSinceTyping = true
        updateCaretButtonVisibility()
        updateMediaHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        updateCaretButtonVisibility()
        clearMediaHover()
    }

    override func cursorUpdate(with event: NSEvent) {
        if hoveredMedia != nil { mediaCursor.set() } else { super.cursorUpdate(with: event) }
    }

    /// Clicking a photo/video link opens it in Quick Look; ⌥-click edits the link.
    override func mouseDown(with event: NSEvent) {
        if let media = hoveredMedia, !event.modifierFlags.contains(.option) {
            window?.makeFirstResponder(self)
            quickLook(media.file)
            return
        }
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        clearMediaHover()
        super.scrollWheel(with: event)
        updateCaretButtonVisibility()
    }

    override func keyDown(with event: NSEvent) {
        mouseMovedSinceTyping = false
        caretButton.isHidden = true
        super.keyDown(with: event)
    }

    // MARK: Paste / drop

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.fileURL, .png, .tiff] + super.readablePasteboardTypes
    }

    override func paste(_ sender: Any?) {
        if insertMedia(from: .general, at: selectedRange()) { return }
        super.paste(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let point = convert(sender.draggingLocation, from: nil)
        let index = characterIndexForInsertion(at: point)
        if insertMedia(from: sender.draggingPasteboard, at: NSRange(location: index, length: 0)) {
            window?.makeFirstResponder(self)
            return true
        }
        return super.performDragOperation(sender)
    }

    static func isMedia(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return MediaTypes.isAddable(type)
    }

    /// Inserts any photos, videos or audio on the pasteboard. Returns true if it held some,
    /// even if none were added (a large file was declined), so their paths aren't pasted as text.
    private func insertMedia(from pb: NSPasteboard, at range: NSRange) -> Bool {
        var media: [DroppedMedia] = []
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        for url in urls where Self.isMedia(url) {
            media.append(.file(url))
        }
        if media.isEmpty, urls.isEmpty {
            if let png = pb.data(forType: .png) {
                media.append(.data(png, ext: "png"))
            } else if let tiff = pb.data(forType: .tiff),
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                media.append(.data(png, ext: "png"))
            }
        }
        guard !media.isEmpty, let onMedia else { return false }
        let names = onMedia(media)
        if !names.isEmpty { insertMediaLinks(names, at: range) }
        return true
    }

    /// Inserts `![](name)` lines at `range`, on their own lines, undoably.
    func insertMediaLinks(_ names: [String], at range: NSRange) {
        let edit = MarkdownFormatting.mediaLinks(names, in: string, at: range)
        if shouldChangeText(in: edit.range, replacementString: edit.text) {
            replaceCharacters(in: edit.range, with: edit.text)
            didChangeText()
            setSelectedRange(edit.select)
        }
    }
}

/// The faint "+" in the editor's left gutter; darkens to the accent color on hover.
private final class GutterPlusButton: NSButton {
    private var hovering = false { didSet { updateTint() } }

    init() {
        super.init(frame: .zero)
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        image = NSImage(systemSymbolName: "plus.circle", accessibilityDescription: "Add photos or videos")?
            .withSymbolConfiguration(config)
        imagePosition = .imageOnly
        isBordered = false
        refusesFirstResponder = true          // keep the text view's cursor
        toolTip = "Add photos or videos from Photos (⇧⌘I)"
        setAccessibilityLabel("Add photos or videos from Photos")
        updateTint()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateTint() {
        contentTintColor = hovering ? .controlAccentColor : .tertiaryLabelColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func viewDidHide() {
        super.viewDidHide()
        hovering = false
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        // The mouse may already be over the icon when it appears.
        if let window { hovering = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)  // not the text I-beam
    }
}

extension DroppedMedia {
    var displayName: String {
        switch self {
        case .file(let url): return url.lastPathComponent
        case .data: return "pasted image"
        }
    }
}
