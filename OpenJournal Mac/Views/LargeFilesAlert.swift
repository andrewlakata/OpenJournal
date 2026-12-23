import AppKit

extension LargeFiles {
    /// Asks before adding very large files. Returns the media to add: all of it, or
    /// only the smaller files if the large ones are declined.
    static func confirm(_ media: [DroppedMedia], addingTo dir: URL) -> [DroppedMedia] {
        guard let large = LargeFiles(in: media, addingTo: dir) else { return media }
        let alert = NSAlert()
        alert.messageText = large.title
        alert.informativeText = large.message
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: large.declineLabel).keyEquivalent = "\u{1b}"
        NSApp.activate()   // a drop from Finder leaves Finder in front
        return alert.runModal() == .alertFirstButtonReturn ? media : large.others
    }
}
