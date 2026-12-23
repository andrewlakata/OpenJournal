import AppKit

/// Asks before adding files that would take a lot of the journal's (and iCloud's) space.
enum LargeFiles {
    /// Most one- and two-minute iPhone videos are smaller; two minutes of 4K at 60 fps is about 880 MB.
    static let warningBytes = 500_000_000

    /// Returns the media to add: all of it, or only the smaller files if the large ones are declined.
    static func confirm(_ media: [DroppedMedia], addingTo dir: URL) -> [DroppedMedia] {
        let large = media.compactMap { size(of: $0, addingTo: dir) }.filter { $0 > warningBytes }
        guard !large.isEmpty else { return media }

        let total = large.reduce(0, +).formatted(.byteCount(style: .file))
        let one = large.count == 1
        let alert = NSAlert()
        alert.messageText = one ? "Add this large file?" : "Add \(large.count) large files?"
        if one, let item = media.first(where: { isLarge($0, addingTo: dir) }) {
            alert.informativeText = "“\(item.displayName)” is \(total). "
        } else {
            alert.informativeText = "Together they are \(total). "
        }
        alert.informativeText += "\(one ? "It" : "They") will use that much space in your journal folder "
            + "and may take a while to sync."
        alert.addButton(withTitle: "Add")
        // With smaller files alongside, declining still adds those.
        alert.addButton(withTitle: large.count == media.count ? "Cancel" : one ? "Skip Large File" : "Skip Large Files")
            .keyEquivalent = "\u{1b}"
        NSApp.activate()   // a drop from Finder leaves Finder in front
        if alert.runModal() == .alertFirstButtonReturn { return media }
        return media.filter { !isLarge($0, addingTo: dir) }
    }

    private static func isLarge(_ item: DroppedMedia, addingTo dir: URL) -> Bool {
        (size(of: item, addingTo: dir) ?? 0) > warningBytes
    }

    /// Nil for a file already in the entry's folder: it's linked, not copied.
    private static func size(of item: DroppedMedia, addingTo dir: URL) -> Int? {
        switch item {
        case .data(let data, _): return data.count
        case .file(let url):
            if url.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path { return nil }
            return try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize
        }
    }
}
