import Foundation

/// Where the Markdown syntax is in the editor text (`#`, `**`, `*`, `~~`,
/// backticks, `>`, list markers, link targets, photo/video links), so each
/// editor can draw it lighter and keep the words dominant.
enum MarkdownSyntax {
    /// `marker`: punctuation and photo/video links; `linkTarget`: a link's address.
    enum Kind { case marker, linkTarget }

    private static func regex(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: [.anchorsMatchLines])
    }
    private static let fence = regex(#"^ {0,3}(```|~~~).*$"#)
    private static let heading = regex(#"^ {0,3}(#{1,6})(?=\s|$)"#)
    private static let quote = regex(#"^ {0,3}((?:> ?)+)"#)
    private static let listMarker = regex(#"^[ \t]*([-*+]|\d{1,9}[.)])(?=[ \t])"#)
    private static let rule = regex(#"^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)
    private static let media = regex(#"!\[[^\]\n]*\]\([^)\n]*\)"#)
    private static let link = regex(#"(?<!!)(\[)[^\]\n]*(\]\()([^)\n]*)(\))"#)
    private static let code = regex(#"(`+)[^`\n]+?\1"#)
    private static let bold = regex(#"(\*\*|__)(?=\S)[^\n]+?(?<=\S)\1"#)
    private static let strike = regex(#"~~(?=\S)[^\n]+?(?<=\S)~~"#)
    private static let italicStar = regex(#"(?<![*\w])\*(?=[^\s*])[^\n*]*?(?<=[^\s*])\*(?![*\w])"#)
    private static let italicUnderscore = regex(#"(?<![_\w])_(?=[^\s_])[^\n_]*?(?<=[^\s_])_(?![_\w])"#)

    /// The ranges to lighten, and how. Code (fenced blocks and inline
    /// code) is left as it is apart from its fences and backticks.
    static func ranges(in text: String) -> [(NSRange, Kind)] {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var out: [(NSRange, Kind)] = []
        var code: [NSRange] = []
        func inCode(_ r: NSRange) -> Bool { code.contains { NSIntersectionRange($0, r).length > 0 } }
        func each(_ re: NSRegularExpression, _ body: (NSTextCheckingResult) -> Void) {
            re.enumerateMatches(in: text, range: all) { m, _, _ in if let m, !inCode(m.range) { body(m) } }
        }

        // Fenced code blocks: the fence lines are syntax, everything between is code.
        var open: NSRange?
        fence.enumerateMatches(in: text, range: all) { m, _, _ in
            guard let m else { return }
            out.append((m.range, .marker))
            if let start = open {
                code.append(NSRange(location: start.location, length: NSMaxRange(m.range) - start.location))
                open = nil
            } else {
                open = m.range
            }
        }
        if let start = open { code.append(NSRange(location: start.location, length: ns.length - start.location)) }

        // Inline code: dim the backticks, then keep other rules out of it.
        each(Self.code) { m in
            let tick = m.range(at: 1).length
            out.append((NSRange(location: m.range.location, length: tick), .marker))
            out.append((NSRange(location: NSMaxRange(m.range) - tick, length: tick), .marker))
            code.append(m.range)
        }

        each(heading) { out.append(($0.range(at: 1), .marker)) }
        each(quote) { out.append(($0.range(at: 1), .marker)) }
        each(listMarker) { out.append(($0.range(at: 1), .marker)) }
        each(rule) { out.append(($0.range, .marker)) }
        each(media) { out.append(($0.range, .marker)) }
        each(link) { m in
            out.append((m.range(at: 1), .marker))
            out.append((m.range(at: 2), .marker))
            out.append((m.range(at: 3), .linkTarget))
            out.append((m.range(at: 4), .marker))
        }
        // Emphasis: just the delimiters at each end.
        for (re, width) in [(bold, 2), (strike, 2), (italicStar, 1), (italicUnderscore, 1)] {
            each(re) { m in
                out.append((NSRange(location: m.range.location, length: width), .marker))
                out.append((NSRange(location: NSMaxRange(m.range) - width, length: width), .marker))
            }
        }
        return out
    }
}
