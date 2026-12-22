import SwiftUI

@main struct OpenJournalApp: App {
    @State private var settings = AppSettings()
    @State private var store = FileStore()
    @State private var feed = FeedState()
    @State private var nav = Navigator()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(settings)
                .environment(store)
                .environment(feed)
                .environment(nav)
                .onAppear {
                    if let path = settings.rootPath, !settings.reopenFolder(path) {
                        settings.closeJournal()   // can't get back in: ask for the folder again
                    }
                    store.useDayFolders = settings.useDayFolders
                    store.authorName = settings.authorName
                    open()
                    Task.detached(priority: .background) { MediaCache.prune() }   // keep cached photo copies under 1 GB
                }
                .onChange(of: settings.useDayFolders) { store.useDayFolders = settings.useDayFolders }
                .onChange(of: settings.authorName) { store.authorName = settings.authorName }
                .onChange(of: settings.rootPath) {
                    nav.path = []
                    feed.selection = .all
                    feed.search = ""
                    open()
                }
                .onChange(of: scenePhase) { _, phase in
                    // Pick up what synced in while the app was in the background.
                    if phase == .active { store.reload() }
                }
                .onChange(of: store.pendingDownloads) { _, pending in
                    if pending > 0, let root = store.root {
                        Task.detached(priority: .utility) { ICloudDownloads.requestPlaceholders(in: root) }
                    }
                }
        }
    }

    private func open() {
        store.open(root: settings.rootURL)
    }
}

/// Where the journal screen is: the feed, then a post and/or the editor on top.
enum Route: Hashable {
    case post(URL)
    case editor(URL)
}

/// The navigation stack on top of the feed, plus things to ask once a screen has gone.
@Observable
final class Navigator {
    var path: [Route] = []
    /// An entry with nothing in it that was just left: offer to archive it.
    var blankEntry: Entry?

    func open(_ url: URL) { path.append(.post(url)) }
    func edit(_ url: URL) { path.append(.editor(url)) }

    /// Keeps the stack pointing at an entry that was moved (new date, restore);
    /// nil `to` means it went away (archived, deleted), so its screens close.
    func entryMoved(from old: URL, to new: URL?) {
        let old = old.standardizedFileURL
        if let new {
            path = path.map { route in
                switch route {
                case .post(let u) where u.standardizedFileURL == old: return .post(new)
                case .editor(let u) where u.standardizedFileURL == old: return .editor(new)
                default: return route
                }
            }
        } else {
            path.removeAll { route in
                switch route {
                case .post(let u), .editor(let u): return u.standardizedFileURL == old
                }
            }
        }
    }
}

struct RootView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        if settings.isConfigured {
            JournalView()
        } else {
            WelcomeView()
        }
    }
}
