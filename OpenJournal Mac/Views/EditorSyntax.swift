import AppKit

/// Markdown syntax in the editor (`#`, `**`, `*`, `~~`, backticks, `>`, list
/// markers, link targets, photo/video links) is drawn in a lighter colour so the
/// words stay dominant. Only the colour changes, through the layout manager's
/// temporary attributes: the text itself and what gets saved are untouched.
extension ImageTextView {

    /// Punctuation (`#`, `**`, `[`, `](`…) and link targets / media paths.
    static let syntaxColor = NSColor.tertiaryLabelColor
    static let linkTargetColor = NSColor.secondaryLabelColor

    static func syntaxRanges(in text: String) -> [(NSRange, NSColor)] {
        MarkdownSyntax.ranges(in: text).map { ($0.0, $0.1 == .marker ? syntaxColor : linkTargetColor) }
    }

    /// Re-colours the whole text (entries are short, so this is cheap).
    func highlightSyntax() {
        guard let layoutManager else { return }
        let all = NSRange(location: 0, length: (string as NSString).length)
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        for (range, color) in Self.syntaxRanges(in: string) {
            layoutManager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
        }
    }
}
