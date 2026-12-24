import SwiftUI

@main struct OpenJournalApp: App {
    @State private var settings = AppSettings()
    @State private var store = FileStore()
    @State private var feed = FeedState()
    @State private var updater = AppUpdater()

    var body: some Scene {
        // One window: the sidebar stays put and the detail area shows either the
        // feed or the entry being edited.
        Window("OpenJournal", id: "main") {
            ContentView()
                .environment(settings)
                .environment(store)
                .environment(feed)
                .onAppear {
                    store.useDayFolders = settings.useDayFolders
                    store.authorName = settings.authorName
                    store.open(root: settings.rootURL)
                    Task.detached(priority: .background) { MediaCache.prune() }   // keep cached photo copies under 1 GB
                }
                .onChange(of: settings.useDayFolders) { store.useDayFolders = settings.useDayFolders }
                .onChange(of: settings.authorName) { store.authorName = settings.authorName }
                .onChange(of: settings.rootPath) {
                    feed.editing = nil
                    feed.reading = nil
                    feed.feedScroll = nil
                    store.open(root: settings.rootURL)
                }
        }
        .defaultSize(width: 1024, height: 760)   // the first time; after that macOS remembers the window's size
        .commands {
            JournalCommands(settings: settings, store: store, feed: feed)
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.check() }.disabled(!updater.canCheck)
            }
        }

        Settings {
            SettingsView().environment(settings).environment(updater)
        }
    }
}
