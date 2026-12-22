import Foundation
import Observation

enum SidebarItem: Hashable {
    case all, drafts, archived, author(String), tag(String), year(Int), month(Int, Int), conflicts

    /// Archived entries only appear under Archive. Drafts (`status: draft`) only
    /// appear under Drafts and Sync Conflicts, so unfinished entries stay out of the feed.
    func matches(_ e: Entry) -> Bool {
        if self == .archived { return e.isArchived }
        if e.isArchived { return false }
        switch self {
        case .drafts: return e.isDraft
        case .conflicts: return e.isConflictCopy
        default: if e.isDraft { return false }
        }
        switch self {
        case .all, .drafts, .archived, .conflicts: return true
        case .author(let a): return e.author.caseInsensitiveCompare(a) == .orderedSame
        case .tag(let t): return e.tags.contains { $0.caseInsensitiveCompare(t) == .orderedSame }
        case .year(let y): return Calendar.current.component(.year, from: e.created) == y
        case .month(let y, let m):
            let c = Calendar.current.dateComponents([.year, .month], from: e.created)
            return c.year == y && c.month == m
        }
    }
}

/// What the main window shows: the editor when `editing` is set, else a single
/// rendered post when `reading` is set, else the feed (with its filter and search).
/// Leaving the editor returns to the post being read, if there is one.
@Observable
final class FeedState {
    var selection: SidebarItem? = .all
    var search = ""
    var editing: URL?
    var reading: URL?
    /// The feed's scroll position when it was last left, for the filter/search
    /// it was showing then.
    var feedScroll: (key: AnyHashable, y: Double)?

    /// Keeps `reading`/`editing` pointing at an entry that was moved (new date,
    /// restore); nil `to` means it went away (archived, deleted).
    func entryMoved(from old: URL, to new: URL?) {
        if reading == old { reading = new }
        if editing == old { editing = new }
    }

    /// Back to the feed (e.g. a sidebar click).
    func showFeed() {
        editing = nil
        reading = nil
    }
    /// Set for an entry that was just created, so the editor puts the cursor
    /// in its title. Cleared by the editor once used.
    var justCreated: URL?
}

/// Sidebar sections, in the default order. Their order is user-arrangeable.
enum SidebarSection: String, CaseIterable, Identifiable {
    case library, authors, tags, archive
    var id: String { rawValue }
    var title: String {
        switch self {
        case .library: return "Library"
        case .authors: return "Authors"
        case .tags: return "Tags"
        case .archive: return "By Date"
        }
    }
}

/// What the sidebar lists, computed once per render.
struct SidebarData {
    var authors: [String]
    var tags: [String]
    var months: [Int: [Int]]
    var conflicts: Int
    var drafts: Int
    var archived: Int

    /// Drafts and archived entries have their own items, so authors, tags and
    /// dates only count the rest.
    init(_ all: [Entry]) {
        let entries = all.filter { !$0.isDraft && !$0.isArchived }
        authors = Set(entries.map(\.author).filter { !$0.isEmpty }).sorted()
        tags = Set(entries.flatMap(\.tags)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        months = Dictionary(grouping: entries.filter { $0.created != .distantPast }) {
            Calendar.current.component(.year, from: $0.created)
        }.mapValues { Set($0.map { Calendar.current.component(.month, from: $0.created) }).sorted(by: >) }
        conflicts = all.filter { $0.isConflictCopy && !$0.isArchived }.count
        drafts = all.filter { $0.isDraft && !$0.isArchived }.count
        archived = all.filter(\.isArchived).count
    }

    func hasContent(_ section: SidebarSection) -> Bool {
        switch section {
        case .library: return true
        case .authors: return !authors.isEmpty
        case .tags: return !tags.isEmpty
        case .archive: return !months.isEmpty
        }
    }
}

/// What the feed shows for a filter and search: its title, the matching entries
/// and the page HTML. Shared by the Mac and iOS apps.
struct FeedPage {
    var all: [Entry]
    var root: URL?
    var selection: SidebarItem
    var search: String
    var latestCount: Int
    var font: PostFont
    var canEdit: (Entry) -> Bool
    /// How to make a new entry, for the empty feed's message.
    var newEntryHint = "Press ⌘N to write the first one."
    /// Older entries are still being read (see `FileStore.isFullyLoaded`).
    var stillLoading = false

    /// Rendering every entry into one page is fine for years of journaling, but
    /// keep a ceiling so a huge folder stays responsive.
    let maxRendered = 300

    var title: String {
        switch selection {
        case .all: return "Latest"
        case .author(let a): return a
        case .tag(let t): return "#\(t)"
        case .year(let y): return String(y)
        case .month(let y, let m): return "\(DateFormatter().monthSymbols[m - 1]) \(y)"
        case .conflicts: return "Sync Conflicts"
        case .drafts: return "Drafts"
        case .archived: return "Archive"
        }
    }

    var scrollKey: AnyHashable { [AnyHashable(selection), AnyHashable(search)] }

    var filtered: [Entry] {
        let terms = search.lowercased().split(separator: " ").map(String.init)
        return all.filter { e in
            guard selection.matches(e) else { return false }
            guard !terms.isEmpty else { return true }
            let hay = (e.title + "\n" + e.body).lowercased()
            return terms.allSatisfy { hay.contains($0) }
        }
    }

    /// Latest shows the newest N (Settings); search and other filters show every
    /// match, up to a ceiling that keeps huge folders responsive.
    var isLimitedLatest: Bool {
        selection == .all && search.trimmingCharacters(in: .whitespaces).isEmpty
    }
    var displayLimit: Int { isLimitedLatest ? latestCount : maxRendered }

    /// "12 entries", or "50 of 312 entries" when the list is cut short.
    var subtitle: String {
        let total = filtered.count
        let noun = total == 1 ? "entry" : "entries"
        return total > displayLimit ? "\(displayLimit) of \(total) \(noun)" : "\(total) \(noun)"
    }

    var html: String {
        guard let root = root else { return MarkdownRenderer.page(body: "", font: font) }
        let entries = filtered
        let loadingNote = "<p class=\"more\">Older entries are still loading…</p>"
        if entries.isEmpty {
            if stillLoading { return MarkdownRenderer.page(body: loadingNote, font: font) }
            let msg = all.isEmpty ? "No entries yet. \(newEntryHint)"
                : selection == .drafts ? "No drafts. Entries marked Draft in the editor show up here."
                : selection == .archived ? "Nothing archived. Archived entries show up here and can be restored."
                : "No matching entries."
            return MarkdownRenderer.page(body: "<p class=\"empty\">\(msg)</p>", font: font)
        }
        let isLatest = isLimitedLatest
        let limit = displayLimit
        var body = ""
        for e in entries.prefix(limit) { body += article(e, root: root, titleLinks: true) }
        if stillLoading {
            // No running count here: the page stays the same while older years
            // arrive, so it isn't redrawn under the reader.
            body += entries.count > limit && isLatest
                ? "<p class=\"more\">Showing the latest \(limit). Older entries are still loading…</p>"
                : loadingNote
        } else if entries.count > limit {
            body += isLatest
                ? "<p class=\"more\">Showing the latest \(limit) of \(entries.count). Use By Date or search to find older entries, or change how many show in Settings.</p>"
                : "<p class=\"more\">Showing the newest \(limit) of \(entries.count). Use the sidebar or search to narrow down.</p>"
        }
        return MarkdownRenderer.page(body: body, font: font)
    }

    /// One post's HTML. In the feed the title opens the post; when reading a single
    /// post it's plain text.
    func article(_ e: Entry, root: URL, titleLinks: Bool) -> String {
        let esc = MarkdownRenderer.escape
        let edit = esc(EntryLink.actionLink(.edit, for: e.url))
        let open = esc(EntryLink.actionLink(.open, for: e.url))
        var meta = ""
        if !e.author.isEmpty { meta += "<span>\(esc(e.author))</span>" }
        meta += "<span>\(esc(e.created.formatted(date: .long, time: .shortened)))</span>"
        if e.isConflictCopy {
            meta += "<span class=\"warn\" title=\"\(esc(e.url.lastPathComponent))\">⚠︎ Sync conflict copy — compare with the original and merge by hand</span>"
        }
        // The pencil only shows on drafts and on a single post; in the feed the title opens the post.
        // A partner's entry shows a lock there instead, which does nothing.
        var actions = ""
        if e.isDraft || !titleLinks {
            actions = canEdit(e)
                ? "<a class=\"icon\" href=\"\(edit)\" title=\"Edit\" aria-label=\"Edit\">\(Self.editIcon)</a>"
                : "<span class=\"icon locked\" title=\"Only \(esc(e.author)) can edit this entry\" aria-label=\"Locked\">\(Self.lockIcon)</span>"
        }
        if e.isArchived {
            let restore = esc(EntryLink.actionLink(.restore, for: e.url))
            actions += "<a class=\"icon\" href=\"\(restore)\" title=\"Restore to its date folder\" aria-label=\"Restore\">\(Self.restoreIcon)</a>"
            let delete = esc(EntryLink.actionLink(.delete, for: e.url))
            actions += "<a class=\"icon danger\" href=\"\(delete)\" title=\"Delete permanently\" aria-label=\"Delete permanently\">\(Self.trashIcon)</a>"
        } else if e.isDraft {
            let archive = esc(EntryLink.actionLink(.archive, for: e.url))
            actions += "<a class=\"icon caution\" href=\"\(archive)\" title=\"Move to the Archive\" aria-label=\"Archive\">\(Self.archiveIcon)</a>"
        }
        meta += "<span class=\"actions\">\(actions)</span>"
        // Tags get a line of their own under the author and date, so they wrap together.
        if !e.tags.isEmpty {
            meta += "<span class=\"tags\">" + e.tags.map { t in
                "<a class=\"chip\" href=\"\(esc(EntryLink.tagLink(t)))\" title=\"Show entries tagged \(esc(t))\">#\(esc(t))</a>"
            }.joined() + "</span>"
        }
        return """
        <article><header><h2>\(titleLinks ? "<a href=\"\(open)\">\(esc(e.displayTitle))</a>" : esc(e.displayTitle))</h2>
        <div class="meta">\(meta)</div></header>
        <div class="content">\(e.hasNoText ? "<p class=\"draft\">Nothing written yet — <a href=\"\(edit)\">continue this draft</a>.</p>" : MarkdownRenderer.shared.html(for: e, root: root))</div></article>
        """
    }

    // Inline SVG icons (the web view can't use SF Symbols); they follow the text color.
    static let svgOpen = #"<svg viewBox="0 0 16 16" width="15" height="15" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">"#
    /// A pencil over an open square, like SF Symbols' square.and.pencil (the app's Edit icon).
    static let editIcon = svgOpen + #"<path d="M7.6 2.9H4.1a1.3 1.3 0 0 0-1.3 1.3v7.7a1.3 1.3 0 0 0 1.3 1.3h7.7a1.3 1.3 0 0 0 1.3-1.3V8.4"/><path d="M12.1 1.9l1.9 1.9-5.9 5.9-2.5.6.6-2.5z"/></svg>"#
    static let lockIcon = svgOpen + #"<rect x="3.2" y="7" width="9.6" height="6.8" rx="1.3"/><path d="M5.4 7V5a2.6 2.6 0 0 1 5.2 0v2"/></svg>"#
    static let archiveIcon = svgOpen + #"<rect x="2" y="2.8" width="12" height="3.2" rx=".8"/><path d="M3.2 6v6.4a1 1 0 0 0 1 1h7.6a1 1 0 0 0 1-1V6"/><path d="M6.4 8.6h3.2"/></svg>"#
    static let trashIcon = svgOpen + #"<path d="M2.5 4.2h11"/><path d="M6.2 4.2V2.6h3.6v1.6"/><path d="M3.9 4.2l.7 9.2h6.8l.7-9.2"/><path d="M6.6 6.8v4.2M9.4 6.8v4.2"/></svg>"#
    static let restoreIcon = svgOpen + #"<path d="M5.5 3.5L2.8 6.2l2.7 2.7"/><path d="M2.8 6.2h7a3.4 3.4 0 0 1 0 6.8H7"/></svg>"#
}
