import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Lets the editor screen run toolbar commands and insert photo links at the
/// text view's cursor. Each change goes through the text view, so it's one undo step.
@MainActor
final class EditorTextController {
    weak var textView: MarkdownUITextView?
    /// Cursor position remembered when the Photos or Files picker was opened.
    private var pendingRange: NSRange?

    private var text: String { textView?.text ?? "" }
    private var selection: NSRange { textView?.selectedRange ?? NSRange(location: 0, length: 0) }

    func rememberInsertionPoint() {
        guard textView != nil else { return }
        pendingRange = MarkdownFormatting.insertionPoint(in: text, selection: selection, afterCurrentLine: true)
    }

    func forgetInsertionPoint() { pendingRange = nil }

    func insertMediaLinks(_ names: [String]) {
        defer { pendingRange = nil }
        guard !names.isEmpty else { return }
        let range = pendingRange ?? selection
        apply(MarkdownFormatting.mediaLinks(names, in: text, at: range))
    }

    func toggleWrap(_ marker: String) {
        guard let tv = textView else { return }
        apply(MarkdownFormatting.toggleWrap(marker, in: text, selection: selection, word: tv.wordRangeAtCaret()))
    }
    func setHeading(_ level: Int) { apply(MarkdownFormatting.setHeading(level, in: text, selection: selection)) }
    func toggleList(numbered: Bool) { apply(MarkdownFormatting.toggleList(numbered: numbered, in: text, selection: selection)) }
    func toggleLink() { apply(MarkdownFormatting.toggleLink(in: text, selection: selection)) }
    func toggleQuote() { apply(MarkdownFormatting.toggleQuote(in: text, selection: selection)) }

    private func apply(_ edit: TextEdit) {
        guard let tv = textView,
              let start = tv.position(from: tv.beginningOfDocument, offset: edit.range.location),
              let end = tv.position(from: start, offset: edit.range.length),
              let range = tv.textRange(from: start, to: end) else { return }
        if !tv.isFirstResponder { tv.becomeFirstResponder() }
        tv.replace(range, withText: edit.text)   // undoable; tells the delegate
        tv.selectedRange = edit.select
        tv.scrollRangeToVisible(edit.select)
    }
}

/// The Markdown body: a plain monospaced text view with the syntax drawn lighter.
/// Pasted photos and videos are copied next to the entry and linked at the cursor.
/// `header` (title, tags, date…) sits above the text and scrolls with it, so on a
/// small screen with the keyboard up all the room goes to what's being typed;
/// `accessory` (the formatting bar) rides on top of the keyboard.
struct MarkdownEditor: UIViewRepresentable {
    @Binding var text: String
    let controller: EditorTextController
    /// Copies pasted media into the entry's folder and links it at the cursor.
    let addMedia: ([DroppedMedia]) -> Void
    let header: AnyView
    let accessory: AnyView

    static let font = UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)
    /// Lines 1.6× the font size apart, like the Mac editor and the posts.
    static let paragraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = max(font.pointSize * 1.6 - font.lineHeight, 0)
        return style
    }()

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MarkdownUITextView {
        let tv = MarkdownUITextView()
        tv.delegate = context.coordinator
        tv.backgroundColor = .page
        tv.autocapitalizationType = .sentences
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.alwaysBounceVertical = true
        tv.keyboardDismissMode = .interactive
        tv.textContainerInset = UIEdgeInsets(top: 24, left: 16, bottom: 40, right: 16)
        tv.setHeader(header)
        tv.setAccessory(accessory)
        tv.typingAttributes = Self.baseAttributes
        tv.onPasteMedia = { [weak coordinator = context.coordinator] media in
            guard let coordinator else { return }
            coordinator.parent.controller.forgetInsertionPoint()   // from a picker that was cancelled
            coordinator.parent.addMedia(media)
        }
        tv.setMarkdown(text)
        controller.textView = tv
        return tv
    }

    func updateUIView(_ tv: MarkdownUITextView, context: Context) {
        context.coordinator.parent = self
        controller.textView = tv
        tv.setHeader(header)
        tv.setAccessory(accessory)
        if tv.text != text {
            let sel = tv.selectedRange
            tv.setMarkdown(text)
            tv.selectedRange = NSRange(location: min(sel.location, (text as NSString).length), length: 0)
        }
    }

    static var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraphStyle]
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MarkdownEditor
        init(_ parent: MarkdownEditor) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            guard let tv = textView as? MarkdownUITextView else { return }
            tv.highlightSyntax()
            parent.text = tv.text
        }
    }
}

final class MarkdownUITextView: UITextView {
    var onPasteMedia: (([DroppedMedia]) -> Void)?
    private let placeholder = UILabel()
    private var header: UIHostingController<AnyView>?
    private var accessory: UIHostingController<AnyView>?
    /// Space between the header and the first line of text.
    private static let gapBelowHeader: CGFloat = 20

    init() {
        super.init(frame: .zero, textContainer: nil)
        // The text's own font and line spacing, so its lines sit where typed ones will.
        placeholder.attributedText = NSAttributedString(
            string: "Write something here. Paste, or use the photo and file buttons to add photos, videos and audio.",
            attributes: [.font: MarkdownEditor.font, .foregroundColor: UIColor.placeholderText,
                         .paragraphStyle: MarkdownEditor.paragraphStyle])
        placeholder.numberOfLines = 0
        addSubview(placeholder)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Header and keyboard bar

    func setHeader(_ view: AnyView) {
        if let header {
            header.rootView = view
        } else {
            let host = UIHostingController(rootView: view)
            host.view.backgroundColor = .clear
            addSubview(host.view)
            header = host
        }
        setNeedsLayout()
    }

    func setAccessory(_ view: AnyView) {
        if let accessory {
            accessory.rootView = view
            return
        }
        let host = UIHostingController(rootView: view)
        host.view.backgroundColor = .clear
        // No room for the home indicator: the bar sits on the keyboard, and would
        // otherwise ride too high (over the text) each time the keyboard comes back.
        host.safeAreaRegions = []
        let bar = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 52))
        bar.autoresizingMask = .flexibleWidth
        host.view.frame = bar.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        bar.addSubview(host.view)
        inputAccessoryView = bar
        accessory = host
    }

    /// Taps and long presses on the header belong to its fields and buttons, not
    /// to the text below (which would otherwise take them to place the cursor).
    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        if gesture !== panGestureRecognizer, let view = header?.view,
           view.frame.contains(gesture.location(in: self)) { return false }
        return super.gestureRecognizerShouldBegin(gesture)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let view = header?.view {
            let height = view.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height
            view.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
            let top = height + Self.gapBelowHeader
            if abs(textContainerInset.top - top) > 0.5 { textContainerInset.top = top }
        }
        let inset = textContainerInset
        let padding = textContainer.lineFragmentPadding
        let width = bounds.width - inset.left - inset.right - 2 * padding
        let size = placeholder.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        placeholder.frame = CGRect(x: inset.left + padding, y: inset.top, width: width, height: size.height)
        placeholder.isHidden = !text.isEmpty
    }

    /// Replaces the whole text (loading, or a change made elsewhere) and recolours it.
    func setMarkdown(_ markdown: String) {
        attributedText = NSAttributedString(string: markdown, attributes: MarkdownEditor.baseAttributes)
        highlightSyntax()
    }

    /// Draws the Markdown syntax lighter (see `MarkdownSyntax`). Only colours change:
    /// the text, the cursor and undo are untouched.
    func highlightSyntax() {
        placeholder.isHidden = !text.isEmpty
        guard markedTextRange == nil else { return }   // don't disturb Japanese/Chinese input mid-word
        let storage = textStorage
        let all = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.addAttribute(.foregroundColor, value: UIColor.label, range: all)
        for (range, kind) in MarkdownSyntax.ranges(in: storage.string) {
            storage.addAttribute(.foregroundColor, value: kind == .marker ? UIColor.tertiaryLabel : UIColor.secondaryLabel,
                                 range: range)
        }
        storage.endEditing()
        typingAttributes = MarkdownEditor.baseAttributes
    }

    /// The word at the caret, for bold/italic with nothing selected.
    func wordRangeAtCaret() -> NSRange? {
        guard let caret = selectedTextRange?.start,
              let word = tokenizer.rangeEnclosingPosition(caret, with: .word, inDirection: .storage(.backward))
                ?? tokenizer.rangeEnclosingPosition(caret, with: .word, inDirection: .storage(.forward)) else { return nil }
        let start = offset(from: beginningOfDocument, to: word.start)
        return NSRange(location: start, length: offset(from: word.start, to: word.end))
    }

    // MARK: Pasting photos, videos and audio

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), UIPasteboard.general.hasImages || Self.pastedFiles().count > 0 { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        let pb = UIPasteboard.general
        if pb.hasStrings && !pb.hasImages { return super.paste(sender) }
        var media: [DroppedMedia] = Self.pastedFiles()
        if media.isEmpty, let images = pb.images {
            media = images.compactMap { $0.jpegData(compressionQuality: 0.9) }.map { .data($0, ext: "jpg") }
        }
        if media.isEmpty { return super.paste(sender) }
        onPasteMedia?(media)
    }

    private static func pastedFiles() -> [DroppedMedia] {
        UIPasteboard.general.items.compactMap { item in
            for (type, value) in item {
                guard let ut = UTType(type), !ut.conforms(to: .image), MediaTypes.isAddable(ut), let data = value as? Data else { continue }
                return .data(data, ext: ut.preferredFilenameExtension ?? "mov")
            }
            return nil
        }
    }
}

/// A photo, video or audio file to add to an entry: a file (Files, Photos) or pasted data.
enum DroppedMedia {
    case file(URL)
    case data(Data, ext: String)

    var displayName: String {
        switch self {
        case .file(let url): return url.lastPathComponent
        case .data(_, let ext): return "the pasted \(ext.uppercased())"
        }
    }
}
