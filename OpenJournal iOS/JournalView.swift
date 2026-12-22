import SwiftUI

/// The journal: a sidebar of filters (Library, Authors, Tags, By Date) and the
/// feed, with posts and the editor pushed on top. On iPhone the sidebar is the
/// screen behind the feed; on iPad they sit side by side.
struct JournalView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(FileStore.self) private var store
    @Environment(FeedState.self) private var feed
    @Environment(Navigator.self) private var nav
    @State private var showSettings = false
    @State private var columns = NavigationSplitViewVisibility.automatic
    @State private var compactColumn = NavigationSplitViewColumn.detail
    @State private var askName = false

    var body: some View {
        @Bindable var nav = nav
        NavigationSplitView(columnVisibility: $columns, preferredCompactColumn: $compactColumn) {
            JournalSidebar(showSettings: $showSettings) { compactColumn = .detail }
        } detail: {
            NavigationStack(path: $nav.path) {
                FeedScreen()
                    .navigationDestination(for: Route.self) { route in
                        switch route {
                        case .post(let url): PostScreen(url: url)
                        case .editor(let url): EditorScreen(url: url).id(url)
                        }
                    }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsScreen() }
        .sheet(isPresented: $askName) { NamePrompt() }
        .onAppear { if settings.needsName { askName = true } }   // first run (or an old "Me")
        .entryActionAlerts()
        .errorAlert()
    }
}

// MARK: Feed

struct FeedScreen: View {
    @Environment(AppSettings.self) private var settings
    @Environment(FileStore.self) private var store
    @Environment(FeedState.self) private var feed
    @Environment(Navigator.self) private var nav
    @Environment(EntryActionState.self) private var actions
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The web view has drawn a page (its first start takes a moment).
    @State private var pageShown = false

    /// Until the journal has been read and the page drawn, or while iCloud still
    /// has every entry, a loading screen instead of a blank or empty feed.
    private var loading: Bool {
        !store.isLoaded || !pageShown || (store.entries.isEmpty && store.pendingDownloads > 0)
    }

    private var page: FeedPage {
        var page = FeedPage(all: store.entries, root: store.root, selection: feed.selection ?? .all,
                            search: feed.search, latestCount: settings.latestCount, font: settings.postFont,
                            canEdit: settings.canEdit)
        page.newEntryHint = "Tap the New Entry button to write the first one."
        page.stillLoading = !store.isFullyLoaded
        return page
    }

    var body: some View {
        @Bindable var feed = feed
        let page = page
        WebPage(html: page.html, root: store.root, scrollKey: page.scrollKey,
                onOpen: { nav.open($0) },
                onEdit: { url in if canEdit(url) { nav.edit(url) } },
                onArchive: { actions.archive($0) },
                onRestore: { actions.restore($0) },
                onDelete: { actions.confirmDelete($0) },
                onTag: { feed.selection = .tag($0) },
                onLoaded: { pageShown = true })
            .background(Color(uiColor: .page))
            .ignoresSafeArea(edges: .bottom)
            .overlay {
                if loading { LoadingJournalView(pending: store.pendingDownloads) }
            }
            .animation(.easeOut(duration: 0.2), value: loading)
            .searchable(text: $feed.search, prompt: "Search")
            .navigationTitle(page.title)
            .navigationBarTitleDisplayMode(.inline)
            .subtitle(page.subtitle)
            .feedToolbar(compact: sizeClass == .compact) {
                Button { newEntry() } label: { Label("New Entry", systemImage: "square.and.pencil") }
            }
            .refreshable { store.reload() }
    }

    private func canEdit(_ url: URL) -> Bool {
        guard let e = store.entry(at: url) else { return false }
        return settings.canEdit(e)
    }

    private func newEntry() {
        do {
            let url = try store.createEntry(author: settings.newEntryAuthor)
            feed.justCreated = url
            nav.edit(url)
        } catch {
            AlertCenter.show(error.localizedDescription)
        }
    }
}

extension View {
    /// New Entry: on iPhone (iOS 26) at the bottom beside the search field, like
    /// Mail and Notes; otherwise at the top right. Settings is in the sidebar.
    @ViewBuilder
    fileprivate func feedToolbar(compact: Bool, @ViewBuilder newEntry: () -> some View) -> some View {
        if #available(iOS 26.0, *), compact {
            toolbar {
                DefaultToolbarItem(kind: .search, placement: .bottomBar)
                ToolbarSpacer(.fixed, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) { newEntry() }
            }
        } else {
            toolbar {
                ToolbarItem(placement: .primaryAction) { newEntry() }
            }
        }
    }
}

/// Shown while the journal is being read.
struct LoadingJournalView: View {
    /// Entries iCloud hasn't downloaded yet.
    var pending = 0

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text("Loading journal…")
                .font(.headline)
            Text("This may take a few minutes the first time, or while cloud folders sync.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if pending > 0 {
                Label("\(pending) \(pending == 1 ? "entry" : "entries") still downloading from iCloud",
                      systemImage: "icloud.and.arrow.down")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 320)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .page))
        .transition(.opacity)
    }
}

// MARK: One post

struct PostScreen: View {
    let url: URL
    @Environment(AppSettings.self) private var settings
    @Environment(FileStore.self) private var store
    @Environment(FeedState.self) private var feed
    @Environment(Navigator.self) private var nav
    @Environment(EntryActionState.self) private var actions

    var body: some View {
        let entry = store.entries.first { $0.url == url.standardizedFileURL } ?? store.entry(at: url)
        let page = FeedPage(all: store.entries, root: store.root, selection: .all, search: "",
                            latestCount: settings.latestCount, font: settings.postFont, canEdit: settings.canEdit)
        let html: String = if let entry, let root = store.root {
            MarkdownRenderer.page(body: page.article(entry, root: root, titleLinks: false), font: settings.postFont)
        } else {
            MarkdownRenderer.page(body: "<p class=\"empty\">This entry is no longer here.</p>", font: settings.postFont)
        }
        WebPage(html: html, root: store.root, scrollKey: url,
                onEdit: { if let entry, settings.canEdit(entry) { nav.edit($0) } },
                onArchive: { actions.archive($0) },
                onRestore: { actions.restore($0) },
                onDelete: { actions.confirmDelete($0) },
                onTag: { tag in
                    feed.selection = .tag(tag)
                    nav.path = []
                })
            .background(Color(uiColor: .page))
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(entry?.displayTitle ?? "Entry")
            .navigationBarTitleDisplayMode(.inline)
            .subtitle(entry?.author ?? "")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    if let entry, !settings.canEdit(entry) {
                        // A partner's entry: a lock where Edit would be, not tappable.
                        Button {} label: { Label("Locked", systemImage: "lock") }
                            .disabled(true)
                            .accessibilityHint("Only \(entry.author) can edit this entry")
                    } else {
                        Button { nav.edit(url) } label: { Label("Edit", systemImage: "square.and.pencil") }
                            .disabled(entry == nil)
                    }
                }
            }
    }
}

extension View {
    /// The navigation subtitle where the system has one (iOS 26).
    @ViewBuilder func subtitle(_ text: String) -> some View {
        if #available(iOS 26.0, *) { navigationSubtitle(text) } else { self }
    }
}

// MARK: Archive, restore, delete

/// Archive / restore / permanent delete from the feed or a post, with the
/// confirmation for deleting and the question about leaving an empty entry.
@Observable
final class EntryActionState {
    var store: FileStore?
    var nav: Navigator?
    /// An archived entry waiting for the user to confirm permanent deletion.
    var deleting: Entry?

    func archive(_ url: URL) {
        guard let store, let e = store.entry(at: url) else { return }
        do {
            try store.archive(e)
            nav?.entryMoved(from: e.url, to: nil)
        } catch {
            AlertCenter.show("Couldn't archive: \(error.localizedDescription)")
        }
    }

    func restore(_ url: URL) {
        guard let store, let e = store.entry(at: url) else { return }
        do {
            let newURL = try store.restore(e)
            nav?.entryMoved(from: e.url, to: newURL)
        } catch {
            AlertCenter.show("Couldn't restore: \(error.localizedDescription)")
        }
    }

    func confirmDelete(_ url: URL) {
        guard let e = store?.entry(at: url), e.isArchived else { return }
        deleting = e
    }

    func deleteConfirmed() {
        guard let store, let e = deleting else { return }
        deleting = nil
        do {
            try store.deletePermanently(e)
            nav?.entryMoved(from: e.url, to: nil)
        } catch {
            AlertCenter.show("Couldn't delete: \(error.localizedDescription)")
        }
    }

    /// Archives an entry left with no title, tags or text, if it's still empty.
    func archiveBlank(_ entry: Entry) {
        guard let store, let current = store.entry(at: entry.url) else { return }
        guard current.isBlank else {
            AlertCenter.show("“\(current.displayTitle)” has content now, so it was kept.")
            return
        }
        archive(current.url)
    }
}

extension View {
    fileprivate func entryActionAlerts() -> some View { modifier(EntryActionAlerts()) }
}

private struct EntryActionAlerts: ViewModifier {
    @Environment(FileStore.self) private var store
    @Environment(Navigator.self) private var nav
    @State private var actions = EntryActionState()

    func body(content: Content) -> some View {
        content
            .environment(actions)
            .onAppear {
                actions.store = store
                actions.nav = nav
            }
            .alert(deleteTitle, isPresented: Binding(get: { actions.deleting != nil },
                                                    set: { if !$0 { actions.deleting = nil } })) {
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { actions.deleteConfirmed() }
            } message: {
                Text(deleteMessage)
            }
            .alert("Archive this empty entry?", isPresented: Binding(get: { nav.blankEntry != nil },
                                                                    set: { if !$0 { nav.blankEntry = nil } })) {
                Button("Keep Draft", role: .cancel) {}
                Button("Archive") { if let e = nav.blankEntry { actions.archiveBlank(e) } }
            } message: {
                Text("“\(nav.blankEntry?.displayTitle ?? "")” has no title, tags or text. "
                     + "Archive moves it to the Archive (you can restore it); Keep Draft leaves it under Drafts.")
            }
    }

    private var deleteTitle: String { "Permanently delete “\(actions.deleting?.displayTitle ?? "")”?" }

    private var deleteMessage: String {
        guard let e = actions.deleting else { return "" }
        let media = store.mediaOnlyUsedBy(e).count
        return "This deletes the entry"
            + (media == 0 ? "" : " and \(media) \(media == 1 ? "photo or video" : "photos and videos") only it uses")
            + " from the journal folder. This can’t be undone."
    }
}
