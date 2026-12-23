import Foundation

/// Files about to be added that would take a lot of the journal's (and iCloud's)
/// space, and the question to ask first. Each platform shows it as its own alert.
struct LargeFiles {
    /// Most one- and two-minute iPhone videos are smaller; two minutes of 4K at 60 fps is about 880 MB.
    static let warningBytes = 500_000_000

    let title: String
    let message: String
    /// With smaller files alongside, declining still adds those.
    let declineLabel: String
    /// What to add if the large ones are declined.
    let others: [DroppedMedia]

    /// Nil if none of the media is large.
    init?(in media: [DroppedMedia], addingTo dir: URL) {
        let sized = media.map { (item: $0, size: Self.size(of: $0, addingTo: dir) ?? 0) }
        let large = sized.filter { $0.size > Self.warningBytes }
        guard let first = large.first else { return nil }

        let total = large.reduce(0) { $0 + $1.size }.formatted(.byteCount(style: .file))
        let one = large.count == 1
        title = one ? "Add this large file?" : "Add \(large.count) large files?"
        message = (one ? "“\(first.item.displayName)” is \(total). " : "Together they are \(total). ")
            + "\(one ? "It" : "They") will use that much space in your journal folder and may take a while to sync."
        others = sized.filter { $0.size <= Self.warningBytes }.map(\.item)
        declineLabel = others.isEmpty ? "Cancel" : one ? "Skip Large File" : "Skip Large Files"
    }

    /// Nil for a file already in the entry's folder: it's linked, not copied.
    private static func size(of item: DroppedMedia, addingTo dir: URL) -> Int? {
        switch item {
        case .data(let data, _): return data.count
        case .file(let url):
            // Files from the iOS Files app need their own access, even to read the size.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if url.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path { return nil }
            return try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize
        }
    }
}
