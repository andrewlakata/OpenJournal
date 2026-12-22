import CryptoKit
import Foundation

/// A copy of every entry's text with its file's modification date and size, kept
/// in the app's Caches folder (never in the journal) so a journal opens at once
/// and only new or changed files are read again. Each device keeps its own; it's
/// rebuilt from the journal whenever it's missing, stale or from an older version
/// of the app, so deleting it loses nothing.
nonisolated struct EntryIndex: Codable, Sendable {
    struct Item: Codable, Sendable, Equatable {
        var modified: Double
        var size: Int
        var text: String
    }

    /// Bump when the format or what's stored changes; older files are ignored.
    static let currentVersion = 1
    var version = currentVersion
    /// By path relative to the journal folder, e.g. `2026/12/15/2026-12-15-Sam.md`.
    var items: [String: Item] = [:]

    static var directory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appending(path: Bundle.main.bundleIdentifier ?? "OpenJournal").appending(path: "EntryIndex")
    }

    /// One file per journal folder, named by a hash of its path.
    static func file(for root: URL) -> URL {
        let digest = SHA256.hash(data: Data(root.standardizedFileURL.path.utf8))
        let name = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: "\(name).plist")
    }

    static func load(for root: URL) -> EntryIndex {
        guard let data = try? Data(contentsOf: file(for: root)),
              let index = try? PropertyListDecoder().decode(EntryIndex.self, from: data),
              index.version == currentVersion else { return EntryIndex() }
        return index
    }

    func save(for root: URL) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(self) else { return }
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        try? data.write(to: Self.file(for: root), options: .atomic)
        Self.removeUnused()
    }

    /// Nothing changed, but the journal was opened: keep its index from being
    /// removed as unused.
    static func markUsed(for root: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file(for: root).path)
    }

    /// Indexes of journal folders not opened for 90 days (moved, renamed, or a
    /// journal no longer used) are removed; they'd be rebuilt if it's opened again.
    private static func removeUnused() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-90 * 24 * 3600)
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for f in files {
            let modified = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < cutoff { try? fm.removeItem(at: f) }
        }
    }

    /// The file's modification date and size, as the file system (or the cloud
    /// provider, for a file that isn't downloaded) reports them.
    static func stamp(_ url: URL) -> (modified: Double, size: Int)? {
        guard let v = try? url.resourceValues(forKeys: stampKeys),
              let date = v.contentModificationDate else { return nil }
        return (date.timeIntervalSinceReferenceDate, v.fileSize ?? -1)
    }

    static let stampKeys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
}
