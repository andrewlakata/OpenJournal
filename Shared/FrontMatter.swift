import Foundation

/// A minimal YAML front-matter model for the fixed set of keys this app uses.
///
/// Fields are kept in file order with their raw YAML text, so unknown keys (and
/// comments, block lists, etc.) round-trip unchanged when we re-save.
nonisolated struct FrontMatter: Hashable {
    struct Field: Hashable {
        /// `nil` for lines that are not `key: value` (comments, blank lines).
        var key: String?
        /// Everything after `key:` (leading space trimmed), including any
        /// continuation lines. For key-less lines, the whole line.
        var raw: String
    }

    var fields: [Field] = []

    // MARK: Splitting a document

    /// Splits a Markdown file into front matter and body. Files without front
    /// matter get an empty `FrontMatter` and the whole text as body.
    static func split(_ text: String) -> (FrontMatter, String) {
        var text = text.replacingOccurrences(of: "\r\n", with: "\n")
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        guard text.hasPrefix("---\n") else { return (FrontMatter(), text) }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard let end = lines.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }) else {
            return (FrontMatter(), text)
        }
        let fm = parse(lines[1..<end].map(String.init))
        var body = lines[(end + 1)...].joined(separator: "\n")
        if body.hasPrefix("\n") { body.removeFirst() }  // blank line after the closing ---
        return (fm, body)
    }

    static func parse(_ lines: [String]) -> FrontMatter {
        var fm = FrontMatter()
        for line in lines {
            let isTopLevel = !(line.first?.isWhitespace ?? true) && !line.hasPrefix("- ") && !line.hasPrefix("#")
            if isTopLevel, let colon = line.firstIndex(of: ":") {
                let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let rest = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                fm.fields.append(Field(key: key, raw: rest))
            } else if !line.trimmingCharacters(in: .whitespaces).isEmpty,
                      !line.hasPrefix("#"), let last = fm.fields.indices.last, fm.fields[last].key != nil {
                fm.fields[last].raw += "\n" + line          // continuation (block list, folded text)
            } else {
                fm.fields.append(Field(key: nil, raw: line)) // comment / blank line
            }
        }
        return fm
    }

    func serialize(body: String) -> String {
        var out = "---\n"
        for f in fields {
            if let key = f.key {
                out += f.raw.isEmpty ? "\(key):\n" : (f.raw.hasPrefix("\n") ? "\(key):\(f.raw)\n" : "\(key): \(f.raw)\n")
            } else {
                out += f.raw + "\n"
            }
        }
        out += "---\n\n" + body
        if !out.hasSuffix("\n") { out += "\n" }
        return out
    }

    // MARK: Typed accessors

    func raw(_ key: String) -> String? { fields.first { $0.key == key }?.raw }

    mutating func setRaw(_ key: String, _ raw: String) {
        if let i = fields.firstIndex(where: { $0.key == key }) {
            fields[i].raw = raw
        } else {
            fields.append(Field(key: key, raw: raw))
        }
    }

    func string(_ key: String) -> String? {
        guard let raw = raw(key) else { return nil }
        return Self.decodeScalar(raw)
    }

    mutating func setString(_ key: String, _ value: String) {
        setRaw(key, Self.encodeScalar(value))
    }

    func date(_ key: String) -> Date? {
        guard let s = string(key) else { return nil }
        return Self.parseDate(s)
    }

    mutating func setDate(_ key: String, _ date: Date) {
        setRaw(key, Self.formatDate(date))
    }

    /// Reads `[a, b]` flow lists, `- a` block lists, or a single scalar.
    func list(_ key: String) -> [String] {
        guard let raw = raw(key) else { return [] }
        let trimmed = Self.stripComment(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
            return trimmed.dropFirst().dropLast()
                .split(separator: ",")
                .map { Self.decodeScalar(String($0)) }
                .filter { !$0.isEmpty }
        }
        if trimmed.hasPrefix("-") {
            return trimmed.split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.hasPrefix("-") }
                .map { Self.decodeScalar(String($0.dropFirst())) }
                .filter { !$0.isEmpty }
        }
        let single = Self.decodeScalar(raw)
        return single.isEmpty ? [] : [single]
    }

    mutating func setList(_ key: String, _ values: [String]) {
        setRaw(key, "[" + values.map(Self.encodeScalar).joined(separator: ", ") + "]")
    }

    // MARK: Scalars

    static func stripComment(_ s: String) -> String {
        // A ` #` outside quotes starts a comment.
        var inSingle = false, inDouble = false
        var prev: Character = " "
        for (i, c) in zip(s.indices, s) {
            if c == "'" && !inDouble { inSingle.toggle() }
            if c == "\"" && !inSingle && prev != "\\" { inDouble.toggle() }
            if c == "#" && !inSingle && !inDouble && prev.isWhitespace { return String(s[..<i]) }
            prev = c
        }
        return s
    }

    static func decodeScalar(_ raw: String) -> String {
        let s = stripComment(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\"") {
            var out = ""
            var escaping = false
            for c in s.dropFirst().dropLast() {
                if escaping {
                    switch c {
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    default: out.append(c)
                    }
                    escaping = false
                } else if c == "\\" {
                    escaping = true
                } else {
                    out.append(c)
                }
            }
            return out
        }
        if s.count >= 2, s.hasPrefix("'"), s.hasSuffix("'") {
            return String(s.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return s
    }

    static func encodeScalar(_ value: String) -> String {
        let special = CharacterSet(charactersIn: ":#[]{},&*!|>'\"%@`\n\t\\")
        let needsQuotes = value.isEmpty
            || value.rangeOfCharacter(from: special) != nil
            || value.first?.isWhitespace == true || value.last?.isWhitespace == true
            || value.hasPrefix("-") || value.hasPrefix("?")
            || ["true", "false", "yes", "no", "null", "~", "on", "off"].contains(value.lowercased())
            || Double(value) != nil
        guard needsQuotes else { return value }
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }

    // MARK: Dates

    static func formatDate(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f.string(from: date)
    }

    static func parseDate(_ s: String) -> Date? {
        if let d = fastISODate(s) { return d }
        for iso in isoParsers { if let d = iso.date(from: s) { return d } }
        // Tolerate "2026-11-25 22:29" style dates typed by hand.
        for df in handTypedParsers { if let d = df.date(from: s) { return d } }
        return nil
    }

    /// `2026-11-25T22:29:00-05:00` (what the app writes), also with `Z` or
    /// fractional seconds, read without a formatter: thousands of entries are read
    /// at once and formatters are slow. Anything else goes to the formatters.
    static func fastISODate(_ s: String) -> Date? {
        let b = Array(s.utf8)
        guard b.count >= 20, b[4] == 45, b[7] == 45, b[10] == 84 || b[10] == 116 || b[10] == 32,
              b[13] == 58, b[16] == 58 else { return nil }
        func num(_ from: Int, _ len: Int) -> Int? {
            var v = 0
            for i in from..<from + len {
                guard i < b.count, b[i] >= 48, b[i] <= 57 else { return nil }
                v = v * 10 + Int(b[i] - 48)
            }
            return v
        }
        guard let y = num(0, 4), let mo = num(5, 2), let d = num(8, 2),
              let h = num(11, 2), let mi = num(14, 2), let sec = num(17, 2),
              (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60, sec < 61 else { return nil }
        var i = 19
        var fraction = 0.0
        if i < b.count, b[i] == 46 {                     // .123
            i += 1
            var scale = 0.1
            while i < b.count, b[i] >= 48, b[i] <= 57 { fraction += Double(b[i] - 48) * scale; scale /= 10; i += 1 }
        }
        guard i < b.count else { return nil }
        var offset = 0
        if b[i] == 90 || b[i] == 122 {                   // Z
            guard i + 1 == b.count else { return nil }
        } else if b[i] == 43 || b[i] == 45 {             // +HH:MM / -HH:MM / +HHMM
            let sign = b[i] == 45 ? -1 : 1
            guard let oh = num(i + 1, 2) else { return nil }
            var om = 0
            if i + 3 == b.count {
            } else if i + 6 == b.count, b[i + 3] == 58, let m = num(i + 4, 2) { om = m
            } else if i + 5 == b.count, let m = num(i + 3, 2) { om = m
            } else { return nil }
            offset = sign * (oh * 3600 + om * 60)
        } else { return nil }
        // Days since 1970-01-01 (proleptic Gregorian), from Howard Hinnant's algorithm.
        let yy = mo <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146097 + doe - 719468
        let seconds = Double(days * 86400 + h * 3600 + mi * 60 + sec - offset) + fraction
        return Date(timeIntervalSince1970: seconds)
    }

    // Made once and shared: building a formatter costs far more than using one,
    // and both kinds are safe to use from several threads.
    nonisolated(unsafe) private static let isoParsers: [ISO8601DateFormatter] =
        [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds], [.withFullDate]]
            .map { (opts: ISO8601DateFormatter.Options) in
                let f = ISO8601DateFormatter()
                f.formatOptions = opts
                return f
            }
    nonisolated(unsafe) private static let handTypedParsers: [DateFormatter] =
        ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"].map {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = $0
            return f
        }
}
