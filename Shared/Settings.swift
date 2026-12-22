import Foundation
import Observation

/// The typeface for rendered posts (titles and text).
nonisolated enum PostFont: String, CaseIterable, Identifiable {
    case sans, serif
    var id: String { rawValue }
    var label: String { self == .sans ? "San Francisco" : "New York" }
}

/// Per-Mac settings (never stored in the shared folder).
@Observable
final class AppSettings {
    var rootPath: String? {
        didSet {
            UserDefaults.standard.set(rootPath, forKey: "journalRootPath")
            if let rootPath { rememberRecent(rootPath) }
        }
    }
    /// Whether this Mac's author may edit the entry: with locking on (the default)
    /// only your own entries (and ones with no author) can be edited.
    func canEdit(_ e: Entry) -> Bool {
        !lockOthersEntries || e.author.isEmpty
            || e.author.caseInsensitiveCompare(authorName.trimmingCharacters(in: .whitespaces)) == .orderedSame
    }

    var authorName: String {
        didSet { UserDefaults.standard.set(authorName, forKey: "authorName") }
    }
    /// Entries written by someone else are read-only (a lock instead of Edit).
    var lockOthersEntries: Bool {
        didSet { UserDefaults.standard.set(lockOthersEntries, forKey: "lockOthersEntries") }
    }
    var postFont: PostFont {
        didSet { UserDefaults.standard.set(postFont.rawValue, forKey: "postFont") }
    }
    /// New entries go in a day folder inside the month (`YYYY/MM/DD`), or straight
    /// in the month folder (`YYYY/MM`). Both layouts are always read.
    var useDayFolders: Bool {
        didSet { UserDefaults.standard.set(useDayFolders, forKey: "useDayFolders") }
    }
    /// How many of the newest entries the Latest feed shows.
    static let latestCountRange = 1...1000
    var latestCount: Int {
        didSet {
            let clamped = min(max(latestCount, Self.latestCountRange.lowerBound), Self.latestCountRange.upperBound)
            if clamped != latestCount { latestCount = clamped; return }
            UserDefaults.standard.set(latestCount, forKey: "latestCount")
        }
    }
    /// Journal folders opened before on this Mac, most recent first.
    var recentPaths: [String] {
        didSet { UserDefaults.standard.set(recentPaths, forKey: "recentJournalPaths") }
    }

    private static let maxRecents = 6

    init() {
        rootPath = UserDefaults.standard.string(forKey: "journalRootPath")
        // Start from the account's first name where there is one (Mac), saved so it
        // stays put; otherwise (iPhone) the name is asked for when the journal opens.
        var savedName = UserDefaults.standard.string(forKey: "authorName")?.trimmingCharacters(in: .whitespaces) ?? ""
        if Self.placeholderNames.contains(savedName) { savedName = "" }   // an old stand-in, never chosen
        let name = savedName.isEmpty ? (Self.suggestedAuthorName ?? "") : savedName
        if name != UserDefaults.standard.string(forKey: "authorName") { UserDefaults.standard.set(name, forKey: "authorName") }
        authorName = name
        useDayFolders = UserDefaults.standard.object(forKey: "useDayFolders") as? Bool ?? true
        lockOthersEntries = UserDefaults.standard.object(forKey: "lockOthersEntries") as? Bool ?? true
        postFont = PostFont(rawValue: UserDefaults.standard.string(forKey: "postFont") ?? "") ?? .sans
        let savedCount = UserDefaults.standard.integer(forKey: "latestCount")   // 0 if never set
        latestCount = savedCount == 0 ? 50
            : min(max(savedCount, Self.latestCountRange.lowerBound), Self.latestCountRange.upperBound)
        recentPaths = UserDefaults.standard.stringArray(forKey: "recentJournalPaths") ?? []
        if let rootPath, !recentPaths.contains(rootPath) { recentPaths.insert(rootPath, at: 0) }
    }

    var rootURL: URL? { rootPath.map { URL(fileURLWithPath: $0, isDirectory: true) } }

    /// A journal folder is open. (The name can be empty for a moment, e.g. while
    /// it's being retyped in Settings; that never closes the journal.)
    var isConfigured: Bool { rootURL != nil }

    /// No name set yet: ask for one.
    var needsName: Bool { authorName.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The author written into new entries: the name from Settings, or a stand-in
    /// if it's empty right now.
    var newEntryAuthor: String {
        let name = authorName.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? (Self.suggestedAuthorName ?? "Me") : name
    }

    /// Other recent journals that still exist (the current one excluded).
    var otherRecentPaths: [String] {
        recentPaths.filter { $0 != rootPath && FileManager.default.fileExists(atPath: $0) }
    }

    /// Back to the welcome screen. The folder stays in Recent Journals; nothing on disk changes.
    func closeJournal() {
        rootPath = nil
    }

    func clearRecents() {
        recentPaths = rootPath.map { [$0] } ?? []
    }

    func rememberRecent(_ path: String) {
        var list = recentPaths.filter { $0 != path }
        list.insert(path, at: 0)
        recentPaths = Array(list.prefix(Self.maxRecents))
    }

    nonisolated static func displayName(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }

    nonisolated static func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}
