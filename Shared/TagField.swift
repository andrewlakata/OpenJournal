import Foundation

/// The editor's comma-separated tags field: the tag being typed, the ones before
/// it, and suggestions from tags used elsewhere in the journal.
enum TagField {
    /// The tag being typed (after the last comma), without a leading `#`.
    static func fragment(_ text: String) -> String {
        let last = text.split(separator: ",", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        return last.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    }

    /// Tags already entered before the one being typed.
    static func entered(_ text: String) -> [String] {
        text.split(separator: ",", omittingEmptySubsequences: false).dropLast()
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#")) }
            .filter { !$0.isEmpty }
    }

    /// All the tags in the field.
    static func tags(_ text: String) -> [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#")) }
            .filter { !$0.isEmpty }
    }

    /// The field with the tag being typed replaced by `tag`, ready for the next one.
    static func applying(_ tag: String, to text: String) -> String {
        (entered(text) + [tag]).joined(separator: ", ") + ", "
    }

    /// Tags used elsewhere in the journal, most used first: ones starting with the
    /// typed fragment, then ones containing it. Up to 6, none already entered.
    static func suggestions(from entries: [Entry], excluding url: URL?, text: String) -> [String] {
        // Count per tag ignoring case; show the most common spelling.
        var counts: [String: (spellings: [String: Int], total: Int)] = [:]
        for e in entries where !e.isArchived && e.url != url {
            for tag in e.tags {
                let key = tag.lowercased()
                counts[key, default: ([:], 0)].spellings[tag, default: 0] += 1
                counts[key, default: ([:], 0)].total += 1
            }
        }
        let entered = Set(entered(text).map { $0.lowercased() })
        let fragment = fragment(text).lowercased()
        let ranked = counts.compactMap { key, value -> (tag: String, starts: Bool, total: Int)? in
            guard !entered.contains(key), fragment.isEmpty || key.contains(fragment) else { return nil }
            let spelling = value.spellings.max { $0.value < $1.value }?.key ?? key
            return (spelling, fragment.isEmpty || key.hasPrefix(fragment), value.total)
        }
        return ranked.sorted {
            if $0.starts != $1.starts { return $0.starts }
            if $0.total != $1.total { return $0.total > $1.total }
            return $0.tag.localizedCaseInsensitiveCompare($1.tag) == .orderedAscending
        }.prefix(6).map(\.tag)
    }
}
