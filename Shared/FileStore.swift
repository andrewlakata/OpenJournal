import Foundation
import Observation

/// Reads and writes the Markdown folder. The folder is the source of truth;
/// this class only keeps an in-memory index of it.
@Observable
final class FileStore {
    private(set) var root: URL?
    private(set) var entries: [Entry] = []
    /// False from opening a folder until its first scan is done (which can take a
    /// while when iCloud is still downloading the files).
    private(set) var isLoaded = false
    /// Every entry has been read. The feed shows before this, with the newest
    /// entries; older years keep arriving (and search, tags and counts with them).
    private(set) var isFullyLoaded = false
    /// iCloud placeholders not downloaded yet (`.name.md.icloud`).
    private(set) var pendingDownloads = 0
    /// Entries still in the old `journal/YYYY/…` layout (see `moveOutOfLegacyFolder`).
    private(set) var legacyEntryCount = 0
    private(set) var lastError: String?
    /// New and moved entries go in `YYYY/MM/DD` (true, the default) or straight in
    /// `YYYY/MM` (false). Set from Settings; both layouts are always read.
    var useDayFolders = true
    /// This Mac's author (from Settings). Their entries without a `status` get one
    /// written when the journal is read; a partner's are left for their own Mac.
    var authorName = ""

    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var rescanWanted = false
    /// Entries saved since the running scan began. The scan may have read their
    /// files before the save, so these copies win over the ones it found.
    @ObservationIgnored private var savedDuringScan: [URL: Entry] = [:]

    // MARK: Root

    func open(root: URL?) {
        guard root != self.root else { return }
        self.root = root
        watcher = nil
        scanTask?.cancel()
        scanTask = nil
        rescanWanted = false
        entries = []
        isLoaded = false
        isFullyLoaded = false
        guard let root else { return }
        lastError = nil
        legacyEntryCount = 0
        watcher = FolderWatcher(url: root) { [weak self] in self?.scheduleReload() }
        reload()
    }

    // MARK: Loading

    func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }

    /// Reads the journal again. A folder opened before shows at once from this
    /// device's index (`EntryIndex`) while the files are checked. The first read of
    /// a folder shows the newest entries as soon as they're in and keeps adding
    /// older ones. Later reads
    /// (a partner's entry synced in, back from the background) swap the whole
    /// list in at the end, so the feed never shrinks halfway. A reload asked
    /// for during a read runs once that read is done.
    func reload() {
        guard let root else { return }
        if scanTask != nil { rescanWanted = true; return }
        savedDuringScan = [:]
        let author = authorName
        let progressive = !isLoaded
        let presenter = watcher?.filePresenter
        let legacyPrefix = root.appending(path: Self.legacyFolder).standardizedFileURL.path + "/"
        let publish: @MainActor (ScanResult) -> Void = { [weak self] result in
            guard let self, root == self.root else { return }
            self.entries = self.keepingSaves(in: result.entries)
            if let pending = result.pending { self.pendingDownloads = pending }
            self.isLoaded = true
            self.isFullyLoaded = result.done
            self.legacyEntryCount = result.entries.filter { $0.url.path.hasPrefix(legacyPrefix) }.count
        }
        scanTask = Task { [weak self] in
            await Task.detached(priority: .userInitiated) {
                await Self.scan(root: root, author: author, presenter: presenter, progressive: progressive, publish: publish)
            }.value
            guard let self, root == self.root else { return }
            self.scanTask = nil
            if self.rescanWanted {
                self.rescanWanted = false
                self.reload()
            }
        }
    }

    /// A scan's entries, with those saved while it ran put back as saved. Without
    /// this, an open editor would take the older text back from a slow scan, and
    /// the next edit would save that over what was written.
    private func keepingSaves(in scanned: [Entry]) -> [Entry] {
        guard !savedDuringScan.isEmpty else { return scanned }
        return scanned.map { savedDuringScan[$0.url] ?? $0 }
            .sorted { $0.created > $1.created }   // `created` may have been edited
    }

    nonisolated struct ScanResult: Sendable {
        var entries: [Entry]
        var pending: Int?      // nil: unknown yet (shown from the index), keep the old count
        var done: Bool
    }

    /// A month folder (or a year's other contents) to read, newest first.
    private nonisolated struct ScanChunk {
        var year: Int
        var month: Int          // 0: files and folders in the year folder that aren't months
        var items: [URL]        // folders are read all the way down
    }

    /// Entries live in year folders (`YYYY/MM/DD/…` or `YYYY/MM/…`) at the root,
    /// in `Archive/`, and in the old `journal/` folder until it's moved out. They're
    /// read a month at a time, newest first, so with years of entries (or a cloud
    /// folder that downloads as it goes) the recent ones show up first.
    /// Your own entries (by `author`) without a `status` get one added, so every
    /// file says whether it's a draft. `updated` isn't changed.
    /// Files that haven't changed since the last read (same modification date and
    /// size) come from the index instead of being read again, which matters most
    /// for cloud folders, where reading can mean downloading.
    nonisolated private static func scan(root: URL, author: String, presenter: NSFilePresenter?,
                                         progressive: Bool,
                                         publish: @escaping @MainActor (ScanResult) -> Void) async {
        let archive = root.appending(path: archiveFolder)
        let known = EntryIndex.load(for: root).items
        var index = EntryIndex()
        var entries: [Entry] = []
        var pending = 0
        var readAny = false
        var progressive = progressive
        var shown = false
        var lastShown = Date.distantPast

        // Opened before: show what was there last time while the files are checked.
        if progressive, !known.isEmpty {
            let items = Array(known)
            let slots = Slots<Entry>(count: items.count)
            DispatchQueue.concurrentPerform(iterations: items.count) { i in
                slots[i] = entry(rel: items[i].key, text: items[i].value.text, root: root, archive: archive)
            }
            let cached = slots.values
            await publish(ScanResult(entries: cached.sorted { $0.created > $1.created }, pending: nil, done: true))
            progressive = false
        }

        for chunk in chunks(in: [root, root.appending(path: legacyFolder), archive]) {
            if Task.isCancelled { return }
            var files: [URL] = []
            var placeholders: [URL] = []
            for item in chunk.items { collect(item, into: &files, placeholders: &placeholders, pending: &pending) }

            var toRead: [(url: URL, rel: String, stamp: (modified: Double, size: Int)?)] = []
            for url in files {
                let rel = relativePath(of: url, root: root)
                let stamp = EntryIndex.stamp(url)
                if let stamp, let item = known[rel], item.modified == stamp.modified, item.size == stamp.size,
                   let e = entry(rel: rel, text: item.text, root: root, archive: archive) {
                    entries.append(e)
                    index.items[rel] = item
                } else {
                    toRead.append((url, rel, stamp))
                }
            }
            // Not downloaded right now (iCloud can evict files to free space): keep
            // showing the last copy read while iCloud fetches it again.
            for url in placeholders {
                // Worked out from the placeholder, which exists (the entry's own
                // path may not standardize the same way, e.g. /private/var).
                let dir = (relativePath(of: url, root: root) as NSString).deletingLastPathComponent
                let name = String(url.lastPathComponent.dropFirst().dropLast(".icloud".count))
                let rel = dir.isEmpty ? name : dir + "/" + name
                if let item = known[rel], let e = entry(rel: rel, text: item.text, root: root, archive: archive) {
                    entries.append(e)
                    index.items[rel] = item
                }
            }
            if !toRead.isEmpty {
                readAny = true
                let byURL = Dictionary(toRead.map { ($0.url.standardizedFileURL, $0) }, uniquingKeysWith: { a, _ in a })
                for (e, text, written) in read(toRead.map(\.url), archive: archive, author: author, presenter: presenter) {
                    entries.append(e)
                    // A file that just had its status written is read again next time.
                    guard !written, let file = byURL[e.url], let stamp = file.stamp else { continue }
                    index.items[file.rel] = EntryIndex.Item(modified: stamp.modified, size: stamp.size, text: text)
                }
            }

            // Show the feed once there's a screenful, then catch up now and then.
            guard progressive else { continue }
            if (!shown && entries.count >= firstBatch) || (shown && Date().timeIntervalSince(lastShown) > 0.5) {
                shown = true
                lastShown = Date()
                let sorted = entries.sorted { $0.created > $1.created }
                await publish(ScanResult(entries: sorted, pending: pending, done: false))
            }
        }
        entries.sort { $0.created > $1.created }
        await publish(ScanResult(entries: entries, pending: pending, done: true))
        if readAny || index.items.count != known.count { index.save(for: root) } else { EntryIndex.markUsed(for: root) }
    }

    /// An entry rebuilt from its text, at `rel` under the journal folder.
    nonisolated private static func entry(rel: String, text: String, root: URL, archive: URL) -> Entry? {
        let url = root.appending(path: rel).standardizedFileURL
        let (fmatter, body) = FrontMatter.split(text)
        return Entry(url: url, frontMatter: fmatter, body: body, isArchived: isInside(url, archive))
    }

    /// Enough entries for the feed to look complete (Latest shows 50 by default).
    nonisolated private static let firstBatch = 60

    /// Every year folder's months, newest first, then each year's leftovers.
    nonisolated private static func chunks(in bases: [URL]) -> [ScanChunk] {
        var chunks: [ScanChunk] = []
        for base in bases {
            for yearDir in yearFolders(in: base) {
                guard let year = Int(yearDir.lastPathComponent) else { continue }
                var other: [URL] = []
                let names = (try? FileManager.default.contentsOfDirectory(atPath: yearDir.path)) ?? []
                for name in names {
                    let url = yearDir.appending(path: name)
                    if name.count == 2, let month = Int(name), (1...12).contains(month) {
                        chunks.append(ScanChunk(year: year, month: month, items: [url]))
                    } else {
                        other.append(url)
                    }
                }
                if !other.isEmpty { chunks.append(ScanChunk(year: year, month: 0, items: other)) }
            }
        }
        return chunks.sorted { ($0.year, $0.month) > ($1.year, $1.month) }
    }

    /// The entry files at or under `url`. iCloud placeholders for entries
    /// (`.name.md.icloud`, not downloaded yet) are counted and listed too.
    nonisolated private static func collect(_ url: URL, into files: inout [URL], placeholders: inout [URL],
                                            pending: inout Int) {
        func add(_ item: URL) {
            let n = item.lastPathComponent
            if n.hasSuffix(".md.icloud"), n.hasPrefix(".") {
                pending += 1
                placeholders.append(item)
            } else if isEntryFile(n) {
                files.append(item)
            }
        }
        let name = url.lastPathComponent
        if name.hasSuffix(".icloud") || isEntryFile(name) { add(url); return }
        guard name != ".trash",
              let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(EntryIndex.stampKeys),
                                                    options: [.skipsPackageDescendants]) else { return }
        for case let item as URL in e {
            if item.lastPathComponent == ".trash" { e.skipDescendants(); continue }
            add(item)
        }
    }

    nonisolated private static func isEntryFile(_ name: String) -> Bool {
        !name.hasPrefix(".") && (name as NSString).pathExtension.lowercased() == "md"
    }

    /// Reads a month's entries, several at a time (a cloud folder may be fetching
    /// each one), and writes the derived status into your own files. Gives each
    /// entry with the text read and whether the file was then written.
    nonisolated private static func read(_ files: [URL], archive: URL, author: String,
                                         presenter: NSFilePresenter?) -> [(Entry, String, Bool)] {
        let texts = readTexts(files, presenter: presenter)
        let slots = Slots<(Entry, String, Bool)>(count: files.count)
        DispatchQueue.concurrentPerform(iterations: files.count) { i in
            let url = files[i]
            guard let text = texts[i] else { return }
            let (fmatter, body) = FrontMatter.split(text)
            var entry = Entry(url: url.standardizedFileURL, frontMatter: fmatter, body: body,
                              isArchived: isInside(url, archive))
            var written = false
            if entry.storedStatus == nil, !entry.isConflictCopy, !author.isEmpty, sameName(entry.author, author) {
                entry.status = entry.status   // writes the derived status
                writeText(entry.frontMatter.serialize(body: body), to: url, presenter: presenter)
                written = true
            }
            slots[i] = (entry, text, written)
        }
        return slots.values
    }

    /// Reads a text file through file coordination, so iCloud Drive or another
    /// provider (Dropbox, Google Drive…) can fetch it first if it's only in the cloud.
    nonisolated static func readText(_ url: URL, presenter: NSFilePresenter? = nil) -> String? {
        var text: String?
        var error: NSError?
        NSFileCoordinator(filePresenter: presenter).coordinate(readingItemAt: url, options: [], error: &error) {
            text = try? String(contentsOf: $0, encoding: .utf8)
        }
        return text
    }

    /// Reads many text files under one coordinated claim (one round trip to the
    /// system rather than one per file), several at a time. `nil` where a file
    /// couldn't be read.
    nonisolated static func readTexts(_ urls: [URL], presenter: NSFilePresenter?) -> [String?] {
        guard !urls.isEmpty else { return [] }
        let slots = Slots<String>(count: urls.count)
        let intents = urls.map { NSFileAccessIntent.readingIntent(with: $0) }
        let done = DispatchSemaphore(value: 0)
        NSFileCoordinator(filePresenter: presenter).coordinate(with: intents, queue: coordinationQueue) { error in
            if error == nil {
                DispatchQueue.concurrentPerform(iterations: intents.count) { i in
                    slots[i] = try? String(contentsOf: intents[i].url, encoding: .utf8)
                }
            }
            done.signal()
        }
        done.wait()
        // If the batch failed (one file gone, say), read them one by one.
        if (0..<urls.count).allSatisfy({ slots[$0] == nil }) {
            return urls.map { readText($0, presenter: presenter) }
        }
        return (0..<urls.count).map { slots[$0] }
    }

    nonisolated private static let coordinationQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "FileStore.coordinatedReads"
        return q
    }()

    /// Writes a text file through file coordination (see `readText`).
    nonisolated static func writeText(_ text: String, to url: URL, presenter: NSFilePresenter? = nil) {
        var error: NSError?
        NSFileCoordinator(filePresenter: presenter).coordinate(writingItemAt: url, options: [], error: &error) {
            try? text.write(to: $0, atomically: true, encoding: .utf8)
        }
    }

    /// Subfolders named like a year (four digits), e.g. `2026`.
    nonisolated static func yearFolders(in dir: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.count == 4 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
            .map { dir.appending(path: $0, directoryHint: .isDirectory) }
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    func entry(at url: URL) -> Entry? {
        if let e = entries.first(where: { $0.url == url.standardizedFileURL }) { return e }
        guard let text = Self.readText(url, presenter: watcher?.filePresenter) else { return nil }
        let (fm, body) = FrontMatter.split(text)
        let archived = archiveRoot.map { Self.isInside(url, $0) } ?? false
        return Entry(url: url.standardizedFileURL, frontMatter: fm, body: body, isArchived: archived)
    }

    nonisolated static func isInside(_ url: URL, _ dir: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(dir.standardizedFileURL.path + "/")
    }

    // MARK: Creating

    /// Creates `YYYY/MM/DD/YYYY-MM-DD-<author>.md` (or `YYYY/MM/…` without day
    /// folders) with front matter filled in.
    func createEntry(author: String, date: Date = .now) throws -> URL {
        let dir = try entryFolder(for: date)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let stem = Entry.dayFormatter.string(from: date) + "-" + Self.slug(author)
        let url = Self.uniqueURL(in: dir, stem: stem, ext: "md")

        var fm = FrontMatter()
        fm.setString("title", "")
        fm.setString("author", author)
        fm.setDate("created", date)
        fm.setDate("updated", date)
        fm.setList("tags", [])
        fm.setString("status", EntryStatus.draft.rawValue)
        // .withoutOverwriting: never clobber a file a partner synced in meanwhile.
        try Data(fm.serialize(body: "").utf8).write(to: url, options: .withoutOverwriting)
        reload()
        return url.standardizedFileURL
    }

    /// The existing folder for a year (`YYYY`), month (`YYYY/MM`) or day (`YYYY/MM/DD`):
    /// at the root, else in the old `journal/` folder. Nil if neither exists.
    func archiveFolder(year: Int, month: Int? = nil, day: Int? = nil) -> URL? {
        guard let root else { return nil }
        var rel = String(format: "%04d", year)
        if let month { rel += String(format: "/%02d", month) }
        if let day { rel += String(format: "/%02d", day) }
        return [root, root.appending(path: Self.legacyFolder)]
            .map { $0.appending(path: rel) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Where a new or moved entry for `date` goes: `<root>/YYYY/MM/DD`, or
    /// `<root>/YYYY/MM` when day folders are off.
    func entryFolder(for date: Date) throws -> URL {
        guard let root else { throw StoreError.noRoot }
        return root.appending(path: Self.datePath(for: date, days: useDayFolders))
    }

    /// `YYYY/MM/DD` (or `YYYY/MM`) for a date, in local time.
    nonisolated static func datePath(for date: Date, days: Bool) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        let month = String(format: "%04d/%02d", c.year!, c.month!)
        return days ? month + String(format: "/%02d", c.day!) : month
    }

    // MARK: Moving to match `created`

    /// True if the entry's folder or filename date doesn't match its `created` day.
    /// Either layout counts as matching (`YYYY/MM/DD` or `YYYY/MM`), so changing
    /// the setting never moves existing entries. Archived entries stay put.
    func needsRelocation(_ entry: Entry) -> Bool {
        guard !entry.isConflictCopy, !entry.isArchived, let root else { return false }
        let datePrefix = Entry.dayFormatter.string(from: entry.created)
        let rel = Self.relativePath(of: entry.directory, root: root)
        let inDateFolder = rel == Self.datePath(for: entry.created, days: true)
            || rel == Self.datePath(for: entry.created, days: false)
        return !inDateFolder || !entry.url.lastPathComponent.hasPrefix(datePrefix)
    }

    /// Moves an entry (already saved) to `YYYY/MM/DD/YYYY-MM-DD-<author>.md`
    /// for its `created` date, taking the photos/videos it links to along:
    /// moved if no other entry in the old folder uses them, copied otherwise, and
    /// de-duped (with the link updated) if the name is taken. Returns the new URL.
    func relocate(_ entry: Entry) throws -> URL {
        guard needsRelocation(entry) else { return entry.url }
        // Name: date + author slug (or the old name's suffix if there's no author).
        let oldStem = entry.url.deletingPathExtension().lastPathComponent
        let suffix = entry.author.isEmpty
            ? (oldStem.count > 11 && oldStem.dropFirst(10).hasPrefix("-") ? String(oldStem.dropFirst(11)) : oldStem)
            : Self.slug(entry.author)
        return try move(entry, to: try entryFolder(for: entry.created),
                        stem: Entry.dayFormatter.string(from: entry.created) + "-" + suffix)
    }

    // MARK: Archive (v1 never deletes)

    /// `<root>/Archive`, which mirrors the `YYYY/MM/DD` (or `YYYY/MM`) folders.
    var archiveRoot: URL? { root?.appending(path: Self.archiveFolder) }

    /// "Deleting" an entry: moves it and its photos/videos to the same day (or
    /// month) folder under `Archive/`. Returns the new URL.
    @discardableResult
    func archive(_ entry: Entry) throws -> URL {
        guard let root, let archiveRoot, !entry.isArchived else { return entry.url }
        // Keep the day folder it's actually in (minus the old `journal/` prefix).
        var rel = Self.relativePath(of: entry.directory, root: root)
        if rel.hasPrefix(Self.legacyFolder + "/") { rel.removeFirst(Self.legacyFolder.count + 1) }
        let dayRel = Self.yearFolderPattern(rel) ? rel : Self.datePath(for: entry.created, days: useDayFolders)
        return try move(entry, to: archiveRoot.appending(path: dayRel),
                        stem: entry.url.deletingPathExtension().lastPathComponent)
    }

    /// Moves an archived entry (and its photos/videos) back to its date folder:
    /// the one it was archived from if that still matches its date (either
    /// layout), else where the current setting puts it.
    @discardableResult
    func restore(_ entry: Entry) throws -> URL {
        guard entry.isArchived, let root, let archiveRoot else { return entry.url }
        let rel = Self.relativePath(of: entry.directory, root: archiveRoot)
        let matches = rel == Self.datePath(for: entry.created, days: true)
            || rel == Self.datePath(for: entry.created, days: false)
        let dir = matches ? root.appending(path: rel) : try entryFolder(for: entry.created)
        return try move(entry, to: dir, stem: entry.url.deletingPathExtension().lastPathComponent)
    }

    /// Photos/videos in the entry's folder that only this entry links to (what a
    /// permanent delete would remove along with it).
    func mediaOnlyUsedBy(_ entry: Entry) -> [URL] {
        let dir = entry.directory.standardizedFileURL
        let usedElsewhere = Set(entries
            .filter { $0.directory.standardizedFileURL == dir && $0.url != entry.url }
            .flatMap { MarkdownRenderer.localMediaSources(in: $0.body) }
            .map { $0.removingPercentEncoding ?? $0 })
        return MarkdownRenderer.localMediaSources(in: entry.body)
            .map { $0.removingPercentEncoding ?? $0 }
            .filter { !usedElsewhere.contains($0) }
            .map { dir.appending(path: $0).standardizedFileURL }
            .filter { Self.isInside($0, dir) && FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The only real deletion in the app, and only for archived entries (the UI
    /// confirms first): removes the entry file and the photos/videos only it uses,
    /// then any folders left empty.
    func deletePermanently(_ entry: Entry) throws {
        guard let archiveRoot, entry.isArchived, Self.isInside(entry.url, archiveRoot) else { return }
        let fm = FileManager.default
        for media in mediaOnlyUsedBy(entry) { try fm.removeItem(at: media) }
        try fm.removeItem(at: entry.url)
        entries.removeAll { $0.url == entry.url }
        removeIfEmpty(entry.directory)
        reload()
    }

    /// True for `YYYY/MM/DD` and `YYYY/MM` relative paths.
    nonisolated private static func yearFolderPattern(_ rel: String) -> Bool {
        let parts = rel.split(separator: "/")
        return (parts.count == 2 || parts.count == 3) && parts[0].count == 4
            && parts.allSatisfy { $0.allSatisfy(\.isNumber) }
    }

    /// Moves an (already saved) entry into `newDir` as `stem.md` (de-duped), taking
    /// the photos/videos it links to: moved if no other entry in the old folder
    /// uses them, copied otherwise, and de-duped with the link updated if the
    /// name is taken. Removes the old folder if that leaves it empty.
    private func move(_ entry: Entry, to newDir: URL, stem: String) throws -> URL {
        let fm = FileManager.default
        let oldDir = entry.directory
        try fm.createDirectory(at: newDir, withIntermediateDirectories: true)
        let newURL = Self.uniqueURL(in: newDir, stem: stem, ext: "md")

        // Media: what other entries in the old folder still reference.
        let neighbours = entries.filter { $0.directory.standardizedFileURL == oldDir.standardizedFileURL && $0.url != entry.url }
        let usedElsewhere = Set(neighbours.flatMap { MarkdownRenderer.localMediaSources(in: $0.body) }
                                .map { $0.removingPercentEncoding ?? $0 })
        var body = entry.body
        for src in MarkdownRenderer.localMediaSources(in: entry.body) {
            let rel = src.removingPercentEncoding ?? src
            let from = oldDir.appending(path: rel)
            guard fm.fileExists(atPath: from.path) else { continue }
            let relDir = (rel as NSString).deletingLastPathComponent
            let targetDir = relDir.isEmpty ? newDir : newDir.appending(path: relDir)
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
            let name = (rel as NSString).lastPathComponent
            let sameName = targetDir.appending(path: name)
            if fm.fileExists(atPath: sameName.path), fm.contentsEqual(atPath: from.path, andPath: sameName.path) {
                // Already there, byte for byte (e.g. restoring an entry whose shared
                // photo was copied): keep the link as is. The source is then only a
                // duplicate, so drop it unless another entry in the old folder uses it.
                if !usedElsewhere.contains(rel) { try fm.removeItem(at: from) }
                continue
            }
            let to = Self.uniqueURL(in: targetDir, stem: (name as NSString).deletingPathExtension,
                                    ext: (name as NSString).pathExtension)
            if usedElsewhere.contains(rel) {
                try fm.copyItem(at: from, to: to)
            } else {
                try fm.moveItem(at: from, to: to)
            }
            if to.lastPathComponent != name {
                let newRel = relDir.isEmpty ? to.lastPathComponent : relDir + "/" + to.lastPathComponent
                body = Self.replaceMediaLink(in: body, from: src, to: newRel)
            }
        }

        try fm.moveItem(at: entry.url, to: newURL)
        if body != entry.body {
            var moved = Entry(url: newURL, frontMatter: entry.frontMatter, body: body)
            moved.frontMatter.setDate("updated", .now)
            try moved.frontMatter.serialize(body: body).write(to: newURL, atomically: true, encoding: .utf8)
        }
        removeIfEmpty(oldDir)
        reload()
        return newURL.standardizedFileURL
    }

    /// Rewrites `](src)` / `](<src>)` links to point at `newRel`.
    nonisolated private static func replaceMediaLink(in body: String, from src: String, to newRel: String) -> String {
        let needsBrackets = newRel.rangeOfCharacter(from: CharacterSet(charactersIn: " ()<>")) != nil
        let target = needsBrackets ? "<\(newRel)>" : newRel
        return body
            .replacingOccurrences(of: "](<\(src)>)", with: "](\(target))")
            .replacingOccurrences(of: "](\(src))", with: "](\(target))")
    }

    /// Removes the old day folder (and empty month/year above it) only if nothing is left.
    private func removeIfEmpty(_ dir: URL) {
        guard let root else { return }
        let stop = root.standardizedFileURL
        var current = dir.standardizedFileURL
        let fm = FileManager.default
        while current != stop, current.path.hasPrefix(stop.path + "/") {
            let contents = (try? fm.contentsOfDirectory(atPath: current.path)) ?? ["?"]
            guard contents.allSatisfy({ $0 == ".DS_Store" }) else { return }
            try? fm.removeItem(at: current)
            current = current.deletingLastPathComponent()
        }
    }

    // MARK: Old layout (journal/YYYY/…) → root

    /// Moves the year folders from `<root>/journal/` up to the root, merging into
    /// any year/month folders already there. A day folder is moved as a whole; if
    /// it already exists at the root and any filename clashes, the whole day is
    /// left in `journal/` (still shown) so photo links can't break. Empty folders
    /// left behind are removed. Returns the entries moved and the days skipped.
    func moveOutOfLegacyFolder() -> (moved: Int, skippedDays: [String]) {
        guard let root else { return (0, []) }
        let legacy = root.appending(path: Self.legacyFolder)
        var moved = 0
        var skipped: [String] = []
        let fm = FileManager.default

        func children(_ dir: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { $0 != ".DS_Store" }
                .map { dir.appending(path: $0) }
        }
        func isDir(_ url: URL) -> Bool {
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        func mdCount(_ dir: URL) -> Int {
            children(dir).filter { $0.pathExtension.lowercased() == "md" }.count
        }

        for year in Self.yearFolders(in: legacy) {
            for month in children(year) where isDir(month) {
                for day in children(month) where isDir(day) {
                    let rel = "\(year.lastPathComponent)/\(month.lastPathComponent)/\(day.lastPathComponent)"
                    let target = root.appending(path: rel)
                    do {
                        if !fm.fileExists(atPath: target.path) {
                            try fm.createDirectory(at: target.deletingLastPathComponent(),
                                                   withIntermediateDirectories: true)
                            let count = mdCount(day)
                            try fm.moveItem(at: day, to: target)
                            moved += count
                        } else {
                            let files = children(day)
                            let clash = files.contains { fm.fileExists(atPath: target.appending(path: $0.lastPathComponent).path) }
                            if clash { skipped.append(rel); continue }
                            for file in files {
                                try fm.moveItem(at: file, to: target.appending(path: file.lastPathComponent))
                                if file.pathExtension.lowercased() == "md" { moved += 1 }
                            }
                        }
                    } catch {
                        skipped.append(rel)
                    }
                }
            }
        }
        removeEmptyFolders(in: legacy)
        reload()
        return (moved, skipped)
    }

    /// Deletes folders under (and including) `dir` that hold nothing but `.DS_Store`.
    private func removeEmptyFolders(in dir: URL) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name != ".DS_Store" {
            let child = dir.appending(path: name)
            if (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                removeEmptyFolders(in: child)
            }
        }
        let left = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? ["?"]
        if left.allSatisfy({ $0 == ".DS_Store" }) { try? fm.removeItem(at: dir) }
    }

    // MARK: Saving

    /// Writes the entry, stamping `updated`. `created` is never touched.
    @discardableResult
    func save(_ entry: Entry) throws -> Entry {
        var e = entry
        e.frontMatter.setDate("updated", .now)
        if e.storedStatus == nil { e.status = e.status }   // older entries: write it down
        try e.frontMatter.serialize(body: e.body).write(to: e.url, atomically: true, encoding: .utf8)
        if scanTask != nil { savedDuringScan[e.url.standardizedFileURL] = e }
        if let i = entries.firstIndex(where: { $0.url == e.url }) {
            entries[i] = e
            entries.sort { $0.created > $1.created }   // `created` may have been edited
        }
        return e
    }

    // MARK: Bulk rename (tags, authors)

    typealias BulkResult = (changed: Int, failed: [String])

    /// Renames a tag (case-insensitive match) in every entry that has it. If an
    /// entry already has `newName`, the two merge into one.
    func renameTag(_ oldName: String, to newName: String) -> BulkResult {
        bulkUpdate(where: { $0.tags.contains { Self.sameName($0, oldName) } }) { e in
            var renamed: [String] = []
            for tag in e.tags.map({ Self.sameName($0, oldName) ? newName : $0 })
            where !renamed.contains(where: { Self.sameName($0, tag) }) {
                renamed.append(tag)
            }
            guard renamed != e.tags else { return false }
            e.tags = renamed
            return true
        }
    }

    /// Sets `author` to `newName` on every entry by `oldName` (case-insensitive).
    /// Filenames are left alone: renaming synced files risks conflict copies.
    func renameAuthor(_ oldName: String, to newName: String) -> BulkResult {
        bulkUpdate(where: { Self.sameName($0.author, oldName) }) { e in
            guard e.author != newName else { return false }
            e.frontMatter.setString("author", newName)
            return true
        }
    }

    /// Re-reads each matching file from disk (so a partner's newer edits aren't
    /// overwritten), applies `change`, and saves it if `change` returns true.
    /// Returns how many entries changed and which files couldn't be updated.
    private func bulkUpdate(where matches: (Entry) -> Bool, change: (inout Entry) -> Bool) -> BulkResult {
        var changed = 0
        var failed: [String] = []
        for target in entries.filter(matches) {
            do {
                let text = try String(contentsOf: target.url, encoding: .utf8)
                let (fm, body) = FrontMatter.split(text)
                var e = Entry(url: target.url, frontMatter: fm, body: body, isArchived: target.isArchived)
                guard change(&e) else { continue }
                try save(e)
                changed += 1
            } catch {
                failed.append(target.url.lastPathComponent)
            }
        }
        return (changed, failed)
    }

    nonisolated static func sameName(_ a: String, _ b: String) -> Bool {
        a.caseInsensitiveCompare(b) == .orderedSame
    }

    // MARK: Images

    /// Copies an image into the entry's folder, keeping its name (de-duped).
    /// Returns the filename to reference from Markdown.
    func importImage(from source: URL, into dir: URL) throws -> String {
        let stem = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension
        if source.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL {
            return source.lastPathComponent                       // already there
        }
        let dest = Self.uniqueURL(in: dir, stem: stem, ext: ext)
        try FileManager.default.copyItem(at: source, to: dest)
        return dest.lastPathComponent
    }

    /// Writes pasted image data (no source file) as `pasted-<timestamp>.<ext>`.
    func writeImage(data: Data, ext: String, into dir: URL) throws -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let dest = Self.uniqueURL(in: dir, stem: "pasted-" + f.string(from: .now), ext: ext)
        try data.write(to: dest, options: .withoutOverwriting)
        return dest.lastPathComponent
    }

    // MARK: Helpers

    /// Where entries lived before year folders moved to the root.
    nonisolated static let legacyFolder = "journal"
    /// Archived ("deleted") entries, in their own `YYYY/MM/DD` (or `YYYY/MM`) folders.
    nonisolated static let archiveFolder = "Archive"

    enum StoreError: LocalizedError {
        case noRoot
        var errorDescription: String? { "No journal folder is selected." }
    }

    /// `name.ext`, else `name-2.ext`, `name-3.ext`, …
    nonisolated static func uniqueURL(in dir: URL, stem: String, ext: String) -> URL {
        let fm = FileManager.default
        func make(_ s: String) -> URL { dir.appending(path: ext.isEmpty ? s : "\(s).\(ext)") }
        var url = make(stem)
        var n = 2
        // Also treat an iCloud placeholder of the same name as taken.
        while fm.fileExists(atPath: url.path) ||
              fm.fileExists(atPath: dir.appending(path: ".\(url.lastPathComponent).icloud").path) {
            url = make("\(stem)-\(n)")
            n += 1
        }
        return url
    }

    nonisolated static func slug(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
        var out = ""
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII {
                out.unicodeScalars.append(scalar)
            } else if !out.hasSuffix("-") {
                out += "-"
            }
        }
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return out.isEmpty ? "untitled" : String(out.prefix(60))
    }

    nonisolated static func relativePath(of url: URL, root: URL) -> String {
        let r = root.standardizedFileURL.path
        let p = url.standardizedFileURL.path
        guard p.hasPrefix(r + "/") else { return url.lastPathComponent }
        return String(p.dropFirst(r.count + 1))
    }
}

/// Fixed-size results filled in from several threads, one slot each.
private nonisolated final class Slots<T>: @unchecked Sendable {
    private var items: [T?]
    private let lock = NSLock()
    init(count: Int) { items = Array(repeating: nil, count: count) }
    subscript(i: Int) -> T? {
        get { lock.withLock { items[i] } }
        set { lock.withLock { items[i] = newValue } }
    }
    var values: [T] { lock.withLock { items.compactMap { $0 } } }
}
