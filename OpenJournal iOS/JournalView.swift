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
        // Going back to the feed on iPhone sets this to .sidebar though the feed is what
        // shows; closing a post after that (archive, delete) would skip past the feed.
        .onChange(of: nav.path) { _, path in if !path.isEmpty { compactColumn = .detail } }
        .sheet(isPresented: $showSettings) { SettingsScreen() }
        .sheet(isPresented: $askName) { NamePrompt() }
        .onAppear { if settings.needsName { askName = true } }   // first run (or an old "Me")
        .blankEntryAlert()
        .errorAlert()
    }
}

// MARK: Feed

struct FeedScreen: View {
    @Environment(AppSettings.self) private var settings
    @Environment(FileStore.self) private var store
    @Environment(FeedState.self) private var feed
    @Environment(Navigator.self) private var nav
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
                            search: feed.search, latestCount: settings.latestCount, font: settings.postFont)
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
                onTag: { feed.selection = .tag($0) },
                onLoaded: { pageShown = true })
            .pageBackground()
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
        .pageBackground()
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

    var body: some View {
        let entry = store.entries.first { $0.url == url.standardizedFileURL } ?? store.entry(at: url)
        let page = FeedPage(all: store.entries, root: store.root, selection: .all, search: "",
                            latestCount: settings.latestCount, font: settings.postFont)
        let html: String = if let entry, let root = store.root {
            MarkdownRenderer.page(body: page.article(entry, root: root, titleLinks: false), font: settings.postFont)
        } else {
            MarkdownRenderer.page(body: "<p class=\"empty\">This entry is no longer here.</p>", font: settings.postFont)
        }
        WebPage(html: html, root: store.root, scrollKey: url,
                onEdit: { if let entry, settings.canEdit(entry) { nav.edit($0) } },
                onTag: { tag in
                    feed.selection = .tag(tag)
                    nav.path = []
                })
            .pageBackground()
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

// MARK: Empty entries

extension View {
    fileprivate func blankEntryAlert() -> some View { modifier(BlankEntryAlert()) }
}

/// Asks what to do with an entry that was left with no title, tags or text.
private struct BlankEntryAlert: ViewModifier {
    @Environment(FileStore.self) private var store
    @Environment(Navigator.self) private var nav

    func body(content: Content) -> some View {
        content
            .alert("Archive this empty entry?", isPresented: Binding(get: { nav.blankEntry != nil },
                                                                    set: { if !$0 { nav.blankEntry = nil } })) {
                Button("Keep Draft", role: .cancel) {}
                Button("Archive") { if let e = nav.blankEntry { archive(e) } }
            } message: {
                Text("“\(nav.blankEntry?.displayTitle ?? "")” has no title, tags or text. "
                     + "Archive moves it to the Archive (you can restore it); Keep Draft leaves it under Drafts.")
            }
    }

    /// Archives the entry if it's still empty.
    private func archive(_ entry: Entry) {
        guard let current = store.entry(at: entry.url) else { return }
        guard current.isBlank else {
            AlertCenter.show("“\(current.displayTitle)” has content now, so it was kept.")
            return
        }
        do {
            try store.archive(current)
            nav.entryMoved(from: current.url, to: nil)
        } catch {
            AlertCenter.show("Couldn't archive: \(error.localizedDescription)")
        }
    }
}
