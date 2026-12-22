import UIKit

/// Watches the journal folder for changes made elsewhere (the partner's Mac
/// through iCloud Drive, the Files app) as a file presenter. Calls `onChange` on
/// the main queue. The app also reloads when it comes back to the foreground.
nonisolated final class FolderWatcher: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue.main
    private let onChange: @MainActor () -> Void

    init(url: URL, onChange: @escaping @MainActor () -> Void) {
        presentedItemURL = url
        self.onChange = onChange
        super.init()
        NSFileCoordinator.addFilePresenter(self)
    }

    deinit { NSFileCoordinator.removeFilePresenter(self) }

    /// Passed to coordinated reads and writes so the app isn't told about its own changes.
    var filePresenter: NSFilePresenter? { self }

    private func changed() { MainActor.assumeIsolated { onChange() } }
    func presentedItemDidChange() { changed() }
    func presentedSubitemDidChange(at url: URL) { changed() }
    func presentedSubitemDidAppear(at url: URL) { changed() }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { changed() }
    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        completionHandler(nil)
        changed()
    }
}

/// Files in iCloud Drive that aren't on this device yet show up as
/// `.name.icloud` placeholders: ask iCloud to download the entries. Photos and
/// videos aren't: a journal can hold more than the phone has room for, so each
/// one is fetched when it's about to be shown (`MediaCache`).
nonisolated enum ICloudDownloads {
    static func requestPlaceholders(in root: URL) {
        let fm = FileManager.default
        let dirs = [root, root.appending(path: FileStore.archiveFolder), root.appending(path: FileStore.legacyFolder)]
            .flatMap { FileStore.yearFolders(in: $0) }
        for dir in dirs {
            guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in e {
                let name = url.lastPathComponent
                guard name.hasPrefix("."), name.lowercased().hasSuffix(".md.icloud") else { continue }
                let real = url.deletingLastPathComponent().appending(path: String(name.dropFirst().dropLast(7)))
                try? fm.startDownloadingUbiquitousItem(at: real)
            }
        }
    }
}

extension AppSettings {
    /// iOS gives apps no account or owner name (not even the device's name), so
    /// the name is asked for when the journal first opens (`NamePrompt`).
    static var suggestedAuthorName: String? { nil }

    /// Earlier builds saved "Me" as a stand-in; ask for a real name instead.
    static var placeholderNames: Set<String> { ["Me"] }

    private static let bookmarksKey = "folderBookmarks"

    /// Bookmarks for the journal folders opened on this device, by path. iOS only
    /// lets the app back into a folder the user picked through a bookmark.
    private var bookmarks: [String: Data] {
        get { UserDefaults.standard.dictionary(forKey: Self.bookmarksKey) as? [String: Data] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.bookmarksKey) }
    }

    /// Opens a folder picked in the folder picker: keeps access to it and remembers it.
    func openPickedFolder(_ url: URL) {
        _ = url.startAccessingSecurityScopedResource()
        if let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            bookmarks[url.standardizedFileURL.path] = data
        }
        rootPath = url.standardizedFileURL.path
    }

    /// Regains access to a remembered journal folder (at launch, or switching to a
    /// recent one). Returns false if it can't be reached any more.
    @discardableResult
    func reopenFolder(_ path: String) -> Bool {
        guard let data = bookmarks[path] else {
            // No bookmark needed for a folder in the app's own Documents. Its path
            // changes when the app is reinstalled, so look for it there again.
            if FileManager.default.isReadableFile(atPath: path) { return true }
            guard let moved = Self.inCurrentDocuments(path) else { return false }
            rootPath = moved
            return true
        }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil,
                                 bookmarkDataIsStale: &stale) else { return false }
        _ = url.startAccessingSecurityScopedResource()
        let newPath = url.standardizedFileURL.path
        if stale || newPath != path,
           let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            bookmarks[path] = nil
            bookmarks[newPath] = fresh
        }
        if rootPath != newPath { rootPath = newPath }
        return true
    }

    /// `…/Documents/rest` from an earlier install, in this install's Documents folder.
    private static func inCurrentDocuments(_ path: String) -> String? {
        guard let r = path.range(of: "/Documents/"),
              let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let candidate = docs.appending(path: String(path[r.upperBound...])).standardizedFileURL.path
        return FileManager.default.fileExists(atPath: candidate) ? candidate : nil
    }

    /// Recent journals this device can still open.
    var reopenableRecentPaths: [String] {
        let saved = bookmarks
        return recentPaths.filter { $0 != rootPath && saved[$0] != nil }
    }
}

/// Error messages shown as an alert by the journal screen.
@Observable
final class AlertCenter {
    static let shared = AlertCenter()
    var message: String?

    static func show(_ message: String) { shared.message = message }
}
