import SwiftUI

/// Shared "New Entry" behaviour for the toolbar and menu.
enum EntryActions {
    static func newEntry(settings: AppSettings, store: FileStore, feed: FeedState) {
        guard settings.isConfigured else {
            showError("Choose a journal folder and enter your name in Settings first.")
            return
        }
        do {
            let url = try store.createEntry(author: settings.newEntryAuthor)
            feed.justCreated = url
            feed.reading = nil
            feed.editing = url
        } catch {
            showError(error.localizedDescription)
        }
    }

    /// Asked after leaving the editor for an entry with no title, tags or text.
    static func askAboutBlankEntry(_ entry: Entry, store: FileStore) {
        // Not if the journal folder was switched meanwhile.
        guard let root = store.root,
              entry.url.path.hasPrefix(root.standardizedFileURL.path + "/") else { return }
        let alert = NSAlert()
        alert.messageText = "Archive this empty entry?"
        alert.informativeText = "“\(entry.displayTitle)” has no title, tags or text. "
            + "Archive moves it to the Archive (you can restore it); Keep Draft leaves it under Drafts."
        alert.addButton(withTitle: "Keep Draft")
        alert.addButton(withTitle: "Archive")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        // Re-read in case it changed on disk (e.g. a partner wrote to it) since closing.
        guard let current = store.entry(at: entry.url) else { return }
        guard current.isBlank else {
            showError("“\(current.displayTitle)” has content now, so it was kept.")
            return
        }
        do {
            try store.archive(current)
        } catch {
            showError("Couldn't archive: \(error.localizedDescription)")
        }
    }

    static func showError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "OpenJournal"
        alert.informativeText = message
        alert.runModal()
    }
}

/// "Open Journal…" plus the recent journals, used by the File menu and the sidebar.
struct JournalSwitcherItems: View {
    let settings: AppSettings
    var showOpenButton = true

    var body: some View {
        if showOpenButton {
            Button("Open Journal Folder…") { settings.chooseRootFolder() }
        }
        let recents = settings.otherRecentPaths
        if recents.isEmpty && !showOpenButton {
            Text("No Recent Journals")
        }
        if !recents.isEmpty {
            if showOpenButton { Divider() }
            Section("Recent Journals") {
                ForEach(recents, id: \.self) { path in
                    Button(AppSettings.displayName(path)) { settings.rootPath = path }
                        .help(AppSettings.abbreviated(path))
                }
            }
            Divider()
            Button("Clear Recent Journals") { settings.clearRecents() }
        }
    }
}

struct JournalCommands: Commands {
    let settings: AppSettings
    let store: FileStore
    let feed: FeedState
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Entry") {
                openWindow(id: "main")   // brings the window back if it was closed
                EntryActions.newEntry(settings: settings, store: store, feed: feed)
            }
            .keyboardShortcut("n", modifiers: .command)
            Divider()
            Button("Open Journal Folder…") { settings.chooseRootFolder() }
                .keyboardShortcut("o", modifiers: .command)
            Menu("Open Recent Journal") {
                JournalSwitcherItems(settings: settings, showOpenButton: false)
            }
            Divider()
            Button("Show Journal") { openWindow(id: "main") }
            Button("Reveal Journal Folder in Finder") {
                if let root = settings.rootURL { NSWorkspace.shared.activateFileViewerSelecting([root]) }
            }
            .disabled(settings.rootURL == nil)
            Divider()
            Button("Close Journal") { settings.closeJournal() }
                .disabled(settings.rootURL == nil)
        }
    }
}
