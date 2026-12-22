import Foundation

/// `status:` in an entry's front matter. Drafts only appear under Drafts.
nonisolated enum EntryStatus: String, CaseIterable {
    case draft, published
    var label: String { self == .draft ? "Draft" : "Published" }
}

/// One journal entry: a Markdown file in a `YYYY/MM/DD` folder (or under `Archive/`).
nonisolated struct Entry: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    var frontMatter: FrontMatter {
        didSet { created = Self.created(frontMatter, url) }
    }
    var body: String
    /// Lives under `<root>/Archive/` (set by the store from the path).
    var isArchived = false
    /// `created` from front matter, else the date in the filename. Never the
    /// filesystem creation date (sync and copying change it). Worked out once,
    /// since sorting thousands of entries asks for it constantly.
    private(set) var created: Date

    init(url: URL, frontMatter: FrontMatter, body: String, isArchived: Bool = false) {
        self.url = url
        self.frontMatter = frontMatter
        self.body = body
        self.isArchived = isArchived
        created = Self.created(frontMatter, url)
    }

    private static func created(_ frontMatter: FrontMatter, _ url: URL) -> Date {
        if let d = frontMatter.date("created") { return d }
        let name = url.lastPathComponent
        if name.count >= 10, let d = dayFormatter.date(from: String(name.prefix(10))) { return d }
        return .distantPast
    }

    /// A sync-conflict copy such as "2026-11-25-Sam 2.md".
    var isConflictCopy: Bool {
        url.deletingPathExtension().lastPathComponent.range(of: #" \d+$"#, options: .regularExpression) != nil
    }

    var title: String {
        get { frontMatter.string("title") ?? "" }
        set { frontMatter.setString("title", newValue) }
    }

    var author: String { frontMatter.string("author") ?? "" }

    var tags: [String] {
        get { frontMatter.list("tags") }
        set { frontMatter.setList("tags", newValue) }
    }

    var updated: Date? { frontMatter.date("updated") }

    var directory: URL { url.deletingLastPathComponent() }

    /// The stored `status`, if it's one the app knows.
    var storedStatus: EntryStatus? {
        frontMatter.string("status").flatMap { EntryStatus(rawValue: $0.lowercased()) }
    }

    /// `status` from front matter. Entries from before it existed count as a
    /// draft if they have no body text yet, else as published.
    var status: EntryStatus {
        get { storedStatus ?? (hasNoText ? .draft : .published) }
        set { frontMatter.setString("status", newValue.rawValue) }
    }

    var isDraft: Bool { status == .draft }

    /// No body text yet (a title alone doesn't count as content).
    var hasNoText: Bool { body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Nothing entered at all: no title, tags or body.
    var isBlank: Bool {
        hasNoText && title.trimmingCharacters(in: .whitespaces).isEmpty && tags.isEmpty
    }

    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { return t }
        return Self.longDate.string(from: created)
    }

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static let longDate: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .long
        return f
    }()
}
