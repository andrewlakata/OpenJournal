import Foundation

/// One change to the editor text: replace `range` with `text`, then select `select`.
struct TextEdit: Equatable {
    var range: NSRange
    var text: String
    var select: NSRange
}

/// The editor toolbar's Markdown commands as plain text changes, shared by the
/// Mac and iOS editors. Each returns the edit to apply to `string` for the
/// current `selection`; the editor applies it as one undo step.
enum MarkdownFormatting {

    /// Bold (`**`), italic (`*`), strikethrough (`~~`) or code (`` ` ``): wraps the
    /// selection (or `word`, the word at the caret), or unwraps it if it's already
    /// wrapped. With nothing to wrap, inserts the pair and puts the caret between.
    static func toggleWrap(_ marker: String, in string: String, selection: NSRange, word: NSRange?) -> TextEdit {
        let ns = string as NSString
        var sel = selection
        if sel.length == 0, let word, word.length > 0,
           ns.substring(with: word).contains(where: { $0.isLetter || $0.isNumber }) {
            sel = word
        }
        // Markers must hug the text: `**word** `, not `**word **`.
        while sel.length > 0, ns.substring(with: NSRange(location: sel.location, length: 1)).first?.isWhitespace == true {
            sel.location += 1; sel.length -= 1
        }
        while sel.length > 0, ns.substring(with: NSRange(location: NSMaxRange(sel) - 1, length: 1)).first?.isWhitespace == true {
            sel.length -= 1
        }
        let m = (marker as NSString).length
        func has(_ s: String, at loc: Int) -> Bool {
            let len = (s as NSString).length
            return loc >= 0 && loc + len <= ns.length && ns.substring(with: NSRange(location: loc, length: len)) == s
        }
        let start = sel.location, end = NSMaxRange(sel)
        // Italic `*` next to the text, but not just one half of a bold `**`.
        func wrappedOutside() -> Bool {
            guard has(marker, at: start - m), has(marker, at: end) else { return false }
            if marker == "*" && has("**", at: start - 2) && has("**", at: end) {
                return has("***", at: start - 3) && has("***", at: end)
            }
            return true
        }
        let inner = ns.substring(with: sel)
        func wrappedInside() -> Bool {
            guard (inner as NSString).length >= 2 * m, inner.hasPrefix(marker), inner.hasSuffix(marker) else { return false }
            if marker == "*" && inner.hasPrefix("**") && inner.hasSuffix("**") {
                return inner.hasPrefix("***") && inner.hasSuffix("***")
            }
            return true
        }
        if sel.length > 0 && wrappedOutside() {
            return TextEdit(range: NSRange(location: start - m, length: sel.length + 2 * m), text: inner,
                            select: NSRange(location: start - m, length: sel.length))
        } else if wrappedInside() {
            let unwrapped = (inner as NSString).substring(with: NSRange(location: m, length: (inner as NSString).length - 2 * m))
            return TextEdit(range: sel, text: unwrapped, select: NSRange(location: start, length: (unwrapped as NSString).length))
        } else {
            return TextEdit(range: sel, text: marker + inner + marker, select: NSRange(location: start + m, length: sel.length))
        }
    }

    /// Makes the selected lines a heading (`#`, `##`, `###`), or body text for 0.
    static func setHeading(_ level: Int, in string: String, selection: NSRange) -> TextEdit {
        transformLines(in: string, selection: selection) { lines in
            lines.map { line in
                let text = stripping(headingPrefix, from: line)
                guard level > 0, !text.trimmingCharacters(in: .whitespaces).isEmpty || lines.count == 1 else { return text }
                return String(repeating: "#", count: level) + " " + text
            }
        }
    }

    /// Bulleted (`- `) or numbered (`1. `) list for the selected lines; removes
    /// it if they're all already that kind of list. Blank lines are skipped.
    static func toggleList(numbered: Bool, in string: String, selection: NSRange) -> TextEdit {
        transformLines(in: string, selection: selection) { lines in
            let target = numbered ? numberPrefix : bulletPrefix
            let content = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if !content.isEmpty && content.allSatisfy({ $0.range(of: target, options: .regularExpression) != nil }) {
                return lines.map { stripping(target, from: $0) }
            }
            var n = 0
            return lines.map { line in
                let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
                if blank && lines.count > 1 { return line }
                let indent = String(line.prefix { $0 == " " || $0 == "\t" })
                var text = String(line.dropFirst(indent.count))
                text = stripping(bulletPrefix, from: stripping(numberPrefix, from: text))
                text = stripping(headingPrefix, from: text)
                n += 1
                return indent + (numbered ? "\(n). " : "- ") + text
            }
        }
    }

    /// Makes the selection a link: `[text](https://)` with the address selected,
    /// ready to paste over. A selected address becomes `[](address)` with the
    /// caret in the brackets. Inside an existing link, removes the link and
    /// keeps its text.
    static func toggleLink(in string: String, selection sel: NSRange) -> TextEdit {
        let ns = string as NSString
        let links = (try? NSRegularExpression(pattern: #"(?<!!)\[([^\]\n]*)\]\(([^)\n]*)\)"#))?
            .matches(in: string, range: NSRange(location: 0, length: ns.length)) ?? []
        if let link = links.first(where: { NSLocationInRange(sel.location, $0.range) && NSMaxRange(sel) <= NSMaxRange($0.range) }) {
            let text = ns.substring(with: link.range(at: 1))
            return TextEdit(range: link.range, text: text,
                            select: NSRange(location: link.range.location, length: (text as NSString).length))
        }
        let selected = ns.substring(with: sel).trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = selected.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") {
            return TextEdit(range: sel, text: "[](\(selected))", select: NSRange(location: sel.location + 1, length: 0))
        }
        let address = "https://"
        let textLength = (selected as NSString).length
        return TextEdit(range: sel, text: "[\(selected)](\(address))",
                        select: NSRange(location: sel.location + textLength + 3, length: (address as NSString).length))
    }

    /// Quotes the selected lines (`> `), or unquotes them if they're all quoted.
    /// Blank lines inside a quote get a bare `>` so it stays one quote.
    static func toggleQuote(in string: String, selection: NSRange) -> TextEdit {
        transformLines(in: string, selection: selection) { lines in
            let content = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if !content.isEmpty && content.allSatisfy({ $0.range(of: quotePrefix, options: .regularExpression) != nil }) {
                return lines.map { line in
                    guard let r = line.range(of: quotePrefix, options: .regularExpression) else { return line }
                    return String(line[r.upperBound...])
                }
            }
            return lines.map { line in
                line.trimmingCharacters(in: .whitespaces).isEmpty && lines.count > 1 ? ">" : "> " + line
            }
        }
    }

    /// Where photo/video links go: at the caret, or (`afterCurrentLine`) on the
    /// line below if the caret's line has text, so it isn't split.
    static func insertionPoint(in string: String, selection: NSRange, afterCurrentLine: Bool) -> NSRange {
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: min(selection.location, ns.length), length: 0))
        let lineIsEmpty = ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Never replace selected text with a photo: go after it.
        return afterCurrentLine && !lineIsEmpty ? NSRange(location: NSMaxRange(line), length: 0)
                                                : NSRange(location: NSMaxRange(selection), length: 0)
    }

    /// `![](name)` lines for photos/videos inserted at `range`, each on its own
    /// line (starting a new one if needed), with the caret after them.
    static func mediaLinks(_ names: [String], in string: String, at range: NSRange) -> TextEdit {
        let ns = string as NSString
        let loc = min(range.location, ns.length)
        let range = NSRange(location: loc, length: min(range.length, ns.length - loc))
        let atLineStart = range.location == 0 || ns.character(at: range.location - 1) == 10
        let md = names.map { "![](\(linkTarget($0)))" }.joined(separator: "\n")
        let insertion = (atLineStart ? "" : "\n") + md + "\n"
        return TextEdit(range: range, text: insertion,
                        select: NSRange(location: range.location + (insertion as NSString).length, length: 0))
    }

    /// A file name as a Markdown link target: `<…>` if it has spaces or brackets.
    static func linkTarget(_ name: String) -> String {
        name.rangeOfCharacter(from: CharacterSet(charactersIn: " ()<>")) == nil ? name : "<\(name)>"
    }

    static let quotePrefix = #"^[ \t]*>[ \t]?"#
    static let headingPrefix = #"^#{1,6}[ \t]+"#
    static let bulletPrefix = #"^[ \t]*[-*+][ \t]+"#
    static let numberPrefix = #"^[ \t]*\d+[.)][ \t]+"#

    static func stripping(_ pattern: String, from line: String) -> String {
        guard let r = line.range(of: pattern, options: .regularExpression) else { return line }
        // Keep the indentation for list markers.
        let indent = line[r].prefix { $0 == " " || $0 == "\t" }
        return String(indent) + line[r.upperBound...]
    }

    /// Rewrites the whole lines the selection touches. A caret stays at the end
    /// of its line; a selection covers the rewritten lines.
    private static func transformLines(in string: String, selection sel: NSRange,
                                       _ change: ([String]) -> [String]) -> TextEdit {
        let ns = string as NSString
        let range = ns.lineRange(for: sel)
        var block = ns.substring(with: range)
        let trailingNewline = block.hasSuffix("\n")
        if trailingNewline { block.removeLast() }
        let lines = block.components(separatedBy: "\n")
        let newBlock = change(lines).joined(separator: "\n")
        let newLength = (newBlock as NSString).length
        let select = sel.length == 0 && lines.count == 1
            ? NSRange(location: range.location + newLength, length: 0)
            : NSRange(location: range.location, length: newLength)
        return TextEdit(range: range, text: newBlock + (trailingNewline ? "\n" : ""), select: select)
    }
}
