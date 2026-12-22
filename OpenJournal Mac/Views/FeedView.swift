import SwiftUI

struct FeedView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(FileStore.self) private var store
    @Environment(FeedState.self) private var feed

    private var selection: SidebarItem? { feed.selection }
    private var search: String { feed.search }

    var body: some View {
        @Bindable var feed = feed
        NavigationSplitView {
            JournalSidebar(selection: sidebarSelection)
        } detail: {
            Group {
                if let url = feed.editing {
                    EditorView(url: url).id(url)
                } else if let url = feed.reading {
                    postView(url)
                } else {
                    entryHTMLView(pageHTML, scrollKey: scrollKey,
                                  initialScrollY: feed.feedScroll?.key == scrollKey ? feed.feedScroll?.y ?? 0 : 0,
                                  onLeave: { [scrollKey] y in feed.feedScroll = (scrollKey, y) })
                        .searchable(text: $feed.search, placement: .toolbar, prompt: "Search")
                        .navigationTitle(title)
                        .navigationSubtitle(subtitle)
                }
            }
            // A hairline under the toolbar, matching the sidebar/main-pane divider.
            .safeAreaInset(edge: .top, spacing: 0) { Divider() }
        }
        .toolbar {
            // Only on the feed itself, not while reading one post or editing.
            if feed.editing == nil && feed.reading == nil {
                ToolbarItem {
                    Button { EntryActions.newEntry(settings: settings, store: store, feed: feed) } label: {
                        Label("New Entry", systemImage: "doc.badge.plus")
                    }
                    .help("New Entry (⌘N)")
                }
            }
        }
    }

    /// While reading or editing nothing is highlighted, so any sidebar click
    /// (even on the current filter) goes back to the feed.
    private var sidebarSelection: Binding<SidebarItem?> {
        Binding(get: { feed.editing == nil && feed.reading == nil ? feed.selection : nil },
                set: { item in
                    if let item { feed.selection = item }
                    feed.showFeed()
                })
    }

    /// Only your own entries open in the editor (see `AppSettings.canEdit`).
    private func canEdit(_ url: URL) -> Bool {
        guard let e = store.entries.first(where: { $0.url == url.standardizedFileURL }) ?? store.entry(at: url) else { return false }
        return settings.canEdit(e)
    }

    /// The web view for the feed or a single post, with every link action wired up.
    private func entryHTMLView(_ html: String, scrollKey: AnyHashable, initialScrollY: Double = 0,
                               onLeave: ((Double) -> Void)? = nil) -> some View {
        HTMLView(html: html, root: store.root, scrollKey: scrollKey,
                 onEdit: { if canEdit($0) { feed.editing = $0 } },
                 canEdit: canEdit,
                 onOpen: { feed.reading = $0 },
                 onArchive: archiveFromFeed, onRestore: restoreFromFeed, onDelete: deleteFromFeed,
                 onTag: { tag in
                     feed.selection = .tag(tag)
                     feed.showFeed()
                 },
                 initialScrollY: initialScrollY, onLeave: onLeave)
    }

    // MARK: Reading a single post

    /// One post, rendered and centred like the feed, with Back and Edit.
    private func postView(_ url: URL) -> some View {
        let entry = store.entries.first { $0.url == url.standardizedFileURL } ?? store.entry(at: url)
        let html: String
        if let entry, let root = store.root {
            html = MarkdownRenderer.page(body: page.article(entry, root: root, titleLinks: false), font: settings.postFont)
        } else {
            html = MarkdownRenderer.page(body: "<p class=\"empty\">This entry is no longer here.</p>", font: settings.postFont)
        }
        return entryHTMLView(html, scrollKey: url)
            .navigationTitle(entry?.displayTitle ?? "Entry")
            .navigationSubtitle(entry?.author ?? "")
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button { feed.reading = nil } label: {
                        Label("Back to Feed", systemImage: "chevron.left")
                    }
                    .help("Back to the feed (⌘[)")
                    .keyboardShortcut("[", modifiers: .command)
                }
                ToolbarItem {
                    if let entry, !settings.canEdit(entry) {
                        // A partner's entry: a lock where Edit would be, not clickable.
                        Button {} label: { Label("Locked", systemImage: "lock") }
                            .disabled(true)
                            .help("Only \(entry.author) can edit this entry")
                    } else {
                        Button { feed.editing = url } label: {
                            Label("Edit", systemImage: "square.and.pencil")
                        }
                        .help("Edit (⌘E)")
                        .keyboardShortcut("e", modifiers: .command)
                        .disabled(entry == nil)
                    }
                }
            }
    }

    /// The archive icon in the feed (offered on drafts): moves the entry and its
    /// photos to `Archive/`. Reversible with Restore.
    private func archiveFromFeed(_ url: URL) {
        guard let e = store.entry(at: url) else { return }
        do {
            try store.archive(e)
            feed.entryMoved(from: e.url, to: nil)
        } catch {
            EntryActions.showError("Couldn't archive: \(error.localizedDescription)")
        }
    }

    /// The restore icon on archived entries: moves them back to their date folder.
    private func restoreFromFeed(_ url: URL) {
        guard let e = store.entry(at: url) else { return }
        do {
            let newURL = try store.restore(e)
            feed.entryMoved(from: e.url, to: newURL)
        } catch {
            EntryActions.showError("Couldn't restore: \(error.localizedDescription)")
        }
    }

    /// The trash icon on archived entries: asks, then permanently deletes the
    /// entry and the photos/videos only it uses. Cancel is the default button.
    private func deleteFromFeed(_ url: URL) {
        guard let e = store.entry(at: url), e.isArchived else { return }
        let media = store.mediaOnlyUsedBy(e).count
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Permanently delete “\(e.displayTitle)”?"
        alert.informativeText = "This deletes the entry"
            + (media == 0 ? "" : " and \(media) \(media == 1 ? "media file" : "media files") only it uses")
            + " from the journal folder. This can’t be undone."
        alert.addButton(withTitle: "Cancel")                 // default (Return)
        let delete = alert.addButton(withTitle: "Delete")
        delete.hasDestructiveAction = true
        alert.buttons[0].keyEquivalent = "\r"
        delete.keyEquivalent = ""
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do {
            try store.deletePermanently(e)
            feed.entryMoved(from: e.url, to: nil)
        } catch {
            EntryActions.showError("Couldn't delete: \(error.localizedDescription)")
        }
    }

    /// The feed's title, entries and HTML for the current filter and search.
    private var page: FeedPage {
        var page = FeedPage(all: store.entries, root: store.root, selection: selection ?? .all, search: search,
                            latestCount: settings.latestCount, font: settings.postFont, canEdit: settings.canEdit)
        page.stillLoading = !store.isFullyLoaded
        return page
    }
    private var title: String { page.title }
    private var subtitle: String { page.subtitle }
    private var pageHTML: String { page.html }
    private var scrollKey: AnyHashable { page.scrollKey }
}

/// The journal sidebar; stays visible while the detail area shows the feed or the editor.
struct JournalSidebar: View {
    @Environment(FileStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(FeedState.self) private var feed
    @Binding var selection: SidebarItem?

    // Remembered per Mac across launches.
    @AppStorage("sidebar.libraryExpanded") private var libraryExpanded = true
    @AppStorage("sidebar.authorsExpanded") private var authorsExpanded = true
    @AppStorage("sidebar.tagsExpanded") private var tagsExpanded = true
    @AppStorage("sidebar.archiveExpanded") private var archiveExpanded = true
    @AppStorage("sidebar.sectionOrder") private var sectionOrderRaw = ""
    @AppStorage("sidebar.expandedYears") private var expandedYearsRaw = ""

    var body: some View {
        let data = SidebarData(store.entries)

        List(selection: $selection) {
            journalHeader
                .padding(.bottom, 2)
            let visible = sectionOrder.filter { data.hasContent($0) }
            ForEach(Array(visible.enumerated()), id: \.element) { index, section in
                Section {
                    if isExpanded(section).wrappedValue { rows(for: section, data) }
                } header: {
                    CollapsibleHeader(title: section.title, isExpanded: isExpanded(section),
                                      section: section,
                                      above: index > 0 ? visible[index - 1] : nil,
                                      below: index + 1 < visible.count ? visible[index + 1] : nil,
                                      move: moveSection)
                }
                // macOS 15 adds its own collapse chevron to sidebar sections; ours
                // (in the header) already does that, so turn the system one off.
                .collapsible(false)
            }
        }
        .imageScale(.small)   // slightly smaller row icons; text size unchanged
        .background(SidebarSelectionStyle())   // Finder's grey selection, not the accent blue
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .navigationSplitViewColumnWidth(min: 200, ideal: 230)
    }

    // MARK: Sections

    /// The saved order, with any sections missing from it appended.
    private var sectionOrder: [SidebarSection] {
        let saved = sectionOrderRaw.split(separator: ",").compactMap { SidebarSection(rawValue: String($0)) }
        var order: [SidebarSection] = []
        for s in saved where !order.contains(s) { order.append(s) }
        return order + SidebarSection.allCases.filter { !order.contains($0) }
    }

    /// Moves `section` to `target`'s place (after it when dragging downwards).
    private func moveSection(_ section: SidebarSection, to target: SidebarSection) {
        var order = sectionOrder
        guard section != target, let from = order.firstIndex(of: section),
              let to = order.firstIndex(of: target) else { return }
        order.remove(at: from)
        order.insert(section, at: to)   // indices shift so this lands after target when moving down
        withAnimation(.easeInOut(duration: 0.15)) {
            sectionOrderRaw = order.map(\.rawValue).joined(separator: ",")
        }
    }

    private func isExpanded(_ section: SidebarSection) -> Binding<Bool> {
        switch section {
        case .library: return $libraryExpanded
        case .authors: return $authorsExpanded
        case .tags: return $tagsExpanded
        case .archive: return $archiveExpanded
        }
    }

    @ViewBuilder
    private func rows(for section: SidebarSection, _ data: SidebarData) -> some View {
        switch section {
        case .library:
            Label("Latest", systemImage: "newspaper").sidebarRow(SidebarItem.all, selection: selection)
            Label("Drafts", systemImage: "pencil")
                .badge(data.drafts)
                .sidebarRow(SidebarItem.drafts, selection: selection)
            Label("Archive", systemImage: "archivebox")
                .badge(data.archived)
                .sidebarRow(SidebarItem.archived, selection: selection)
            if data.conflicts > 0 {
                Label("Sync Conflicts (\(data.conflicts))", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).sidebarRow(SidebarItem.conflicts, selection: selection)
            }
        case .authors:
            ForEach(data.authors, id: \.self) { author in
                Label(author, systemImage: "person")
                    .sidebarRow(SidebarItem.author(author), selection: selection)
                    .contextMenu { Button("Rename Author…") { renameAuthor(author) } }
            }
        case .tags:
            ForEach(data.tags, id: \.self) { tag in
                Label(tag, systemImage: "number")
                    .sidebarRow(SidebarItem.tag(tag), selection: selection)
                    .contextMenu { Button("Rename Tag…") { renameTag(tag) } }
            }
        case .archive:
            // Not a DisclosureGroup: its triangle sits on the left and makes the whole
            // list indent every row. Ours sits on the right, like the section headers.
            ForEach(data.months.keys.sorted(by: >), id: \.self) { year in
                let open = expandedYears.contains(year)
                HStack(spacing: 4) {
                    Label(String(year), systemImage: "calendar")
                    Spacer(minLength: 4)
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) { toggleYear(year) }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(open ? "Hide months" : "Show months")
                }
                .sidebarRow(SidebarItem.year(year), selection: selection)
                .contextMenu { revealButton(store.archiveFolder(year: year)) }
                if open {
                    ForEach(data.months[year] ?? [], id: \.self) { m in
                        // A hidden icon keeps month names in line with the year's text.
                        Label {
                            Text(DateFormatter().monthSymbols[m - 1])
                        } icon: {
                            Image(systemName: "calendar").hidden()
                        }
                        .sidebarRow(SidebarItem.month(year, m), selection: selection)
                        .contextMenu { revealButton(store.archiveFolder(year: year, month: m)) }
                    }
                }
            }
        }
    }

    /// Years whose months are showing under By Date (remembered per Mac).
    private var expandedYears: Set<Int> {
        Set(expandedYearsRaw.split(separator: ",").compactMap { Int($0) })
    }

    private func toggleYear(_ year: Int) {
        var years = expandedYears
        if years.contains(year) { years.remove(year) } else { years.insert(year) }
        expandedYearsRaw = years.sorted().map(String.init).joined(separator: ",")
    }

    /// "Reveal in Finder" for an archive folder (disabled if it doesn't exist).
    @ViewBuilder private func revealButton(_ folder: URL?) -> some View {
        Button("Reveal in Finder") {
            if let folder { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
        }
        .disabled(folder == nil)
    }

    /// Asks for a new name and renames the tag in every entry that uses it.
    private func renameTag(_ old: String) {
        let count = store.entries.filter { $0.tags.contains { FileStore.sameName($0, old) } }.count
        guard let new = askForNewName(
            title: "Rename Tag “\(old)”", current: old, what: "tag",
            info: "This changes the tag in \(Self.entries(count)). If the new name is already a tag, the two are merged.",
            clean: { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#")).trimmingCharacters(in: .whitespaces) },
            forbidComma: true) else { return }

        let result = store.renameTag(old, to: new)
        if case .tag(let selected)? = feed.selection, FileStore.sameName(selected, old) {
            feed.selection = .tag(new)
        }
        reportFailures(result)
    }

    /// Asks for a new name and sets it as the author of every entry by `old`.
    private func renameAuthor(_ old: String) {
        let count = store.entries.filter { FileStore.sameName($0.author, old) }.count
        let isMe = FileStore.sameName(settings.authorName, old)
        var info = "This changes the author of \(Self.entries(count)). Filenames stay the same."
        if isMe { info += " Your name in Settings will change too, so new entries use it." }
        guard let new = askForNewName(title: "Rename Author “\(old)”", current: old, what: "name", info: info)
        else { return }

        let result = store.renameAuthor(old, to: new)
        if isMe { settings.authorName = new }
        if case .author(let selected)? = feed.selection, FileStore.sameName(selected, old) {
            feed.selection = .author(new)
        }
        reportFailures(result)
    }

    private static func entries(_ n: Int) -> String { "\(n) \(n == 1 ? "entry" : "entries")" }

    /// A small "Rename" alert with a text field. Returns the cleaned new name, or
    /// nil if cancelled, unchanged, or invalid (an error is shown for invalid).
    private func askForNewName(title: String, current: String, what: String, info: String,
                               clean: (String) -> String = { $0 },
                               forbidComma: Bool = false) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        let field = NSTextField(string: current)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }

        let new = clean(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        if new.isEmpty { EntryActions.showError("A \(what) can't be empty."); return nil }
        if forbidComma && new.contains(",") { EntryActions.showError("A \(what) can't contain a comma."); return nil }
        return new == current ? nil : new
    }

    private func reportFailures(_ result: FileStore.BulkResult) {
        guard !result.failed.isEmpty else { return }
        EntryActions.showError("Updated \(Self.entries(result.changed)), but couldn't update: "
                               + result.failed.joined(separator: ", "))
    }

    /// The open journal, with a menu to switch to another folder.
    /// A row in the list itself (not pinned above it) so its icon gets exactly the
    /// same size, vibrant tint and inactive-window grey as the rows below.
    private var journalHeader: some View {
        Menu {
            JournalSwitcherItems(settings: settings)
            Divider()
            Button("Reveal in Finder") {
                if let root = settings.rootURL { NSWorkspace.shared.activateFileViewerSelecting([root]) }
            }
            Divider()
            Button("Close Journal") { settings.closeJournal() }
        } label: {
            HStack(spacing: 4) {
                Label(settings.rootPath.map(AppSettings.displayName) ?? "No Journal", systemImage: "folder")
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        // The full path is in the tooltip rather than on screen.
        .help(settings.rootPath.map { "\(AppSettings.abbreviated($0)) — click to switch journal" } ?? "Choose a journal folder")
        // Same light rounded fill as a selected row.
        .listRowBackground(
            RoundedRectangle(cornerRadius: 8)
                .fill(.quaternary.opacity(0.5))
                .padding(.horizontal, 10)
        )
    }

    /// The feed is up but older years are still being read.
    private var loadingOlder: Bool { store.isLoaded && !store.isFullyLoaded }

    /// Status messages pinned to the bottom of the sidebar: solid background and
    /// a hairline on top so rows scrolling underneath don't show through. Hidden
    /// when there's nothing to say.
    @ViewBuilder private var footer: some View {
        if loadingOlder || store.pendingDownloads > 0 || store.lastError != nil || store.legacyEntryCount > 0 {
            VStack(spacing: 0) {
                Divider()
                footerMessages
            }
            // The sidebar's own frosted material, blended with what's behind the
            // window (not the rows inside it), so it matches but blocks the list.
            .background(SidebarMaterial())
        }
    }

    private var footerMessages: some View {
        VStack(alignment: .leading, spacing: 4) {
            if loadingOlder {
                Label {
                Text("Loading older entries… \(store.entries.count) so far")
            } icon: {
                ProgressView().controlSize(.small)
            }
            }
            if store.pendingDownloads > 0 {
                Label("\(store.pendingDownloads) waiting for iCloud download", systemImage: "icloud.and.arrow.down")
            }
            if let err = store.lastError {
                Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if store.legacyEntryCount > 0 {
                Button(action: moveOutOfLegacyFolder) {
                    Label("Move \(store.legacyEntryCount) \(store.legacyEntryCount == 1 ? "entry" : "entries") out of the old “journal” folder…",
                          systemImage: "folder.badge.gearshape")
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.link)
                // Files must not move under an open editor.
                .disabled(feed.editing != nil)
                .help(feed.editing != nil ? "Go back to the feed first."
                      : "Year folders now sit directly in the journal folder.")
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
    }

    /// Moves `journal/YYYY/…` up to `YYYY/…` after confirming.
    private func moveOutOfLegacyFolder() {
        let alert = NSAlert()
        alert.messageText = "Move entries out of the “journal” folder?"
        alert.informativeText = "Year folders now sit directly in the journal folder. This moves "
            + "\(Self.entries(store.legacyEntryCount)) and their photos up one level, then removes the empty "
            + "“journal” folder. Your partner’s Mac will pick up the move through sync."
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let result = store.moveOutOfLegacyFolder()
        if !result.skippedDays.isEmpty {
            EntryActions.showError("Moved \(Self.entries(result.moved)). These days were left in “journal” because "
                + "files with the same names already exist at the top level: "
                + result.skippedDays.joined(separator: ", "))
        }
    }
}

/// Sidebar section header: always-visible caret (click to collapse); drag it onto
/// another header to reorder sections, or use Move Up / Move Down from its menu.
private struct CollapsibleHeader: View {
    let title: String
    @Binding var isExpanded: Bool
    let section: SidebarSection
    /// Visible neighbours, for Move Up / Move Down.
    let above: SidebarSection?
    let below: SidebarSection?
    let move: (SidebarSection, SidebarSection) -> Void

    @State private var isDropTarget = false
    @State private var isHovering = false
    private static let dragPrefix = "openjournal-sidebar-section:"

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .padding(.leading, 6)   // lines up with the row icons below
                Spacer()
                // On the right and only while hovering, as in Finder's sidebar.
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 10)
                    .foregroundStyle(.secondary)
                    .opacity(isHovering ? 1 : 0)
                    // Inset so its right edge lines up with the journal selector's (and the
                    // sidebar toggle above it); measured: header content ends 8 pt further right.
                    .padding(.trailing, 8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(.easeInOut(duration: 0.12), value: isHovering)
        .draggable(Self.dragPrefix + section.rawValue) {
            Text(title).font(.headline).padding(6)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        }
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first, raw.hasPrefix(Self.dragPrefix),
                  let dragged = SidebarSection(rawValue: String(raw.dropFirst(Self.dragPrefix.count))) else { return false }
            move(dragged, section)
            return true
        } isTargeted: { isDropTarget = $0 }
        .overlay(alignment: .top) {
            if isDropTarget {
                Capsule().fill(Color.accentColor).frame(height: 2).offset(y: -3)
            }
        }
        .contextMenu {
            Button("Move Up") { if let above { move(section, above) } }.disabled(above == nil)
            Button("Move Down") { if let below { move(section, below) } }.disabled(below == nil)
        }
        .accessibilityLabel(title)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .help(isExpanded ? "Collapse \(title) — drag to reorder" : "Expand \(title) — drag to reorder")
    }
}

/// The sidebar's frosted material, sampling what's behind the window rather than
/// the views underneath it inside the window.
private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Finder's sidebar never takes keyboard focus, so its selection stays the soft
/// grey highlight. SwiftUI's sidebar list does take focus and turns blue; this
/// stops the list's table view from becoming first responder (clicks still select).
private struct SidebarSelectionStyle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = view.window, let content = window.contentView else { return }
            for table in Self.tableViews(in: content) where !table.refusesFirstResponder {
                table.refusesFirstResponder = true
                table.selectionHighlightStyle = .none   // rows draw their own (see sidebarRow)
                if window.firstResponder === table { window.makeFirstResponder(nil) }
            }
        }
    }

    private static func tableViews(in view: NSView) -> [NSTableView] {
        if let table = view as? NSTableView { return [table] }
        return view.subviews.flatMap { tableViews(in: $0) }
    }
}

/// Newer macOS versions make the selected sidebar row's name bold; this keeps
/// every row the same weight (and leaves the counts alone).
private struct SidebarLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label { configuration.title.fontWeight(.regular) } icon: { configuration.icon }
    }
}

extension View {
    /// A selectable sidebar row. The selected row gets the same light rounded fill
    /// as the journal selector instead of the system highlight.
    func sidebarRow(_ item: SidebarItem, selection: SidebarItem?) -> some View {
        labelStyle(SidebarLabelStyle())
            .tag(item)
            .listRowBackground(
                RoundedRectangle(cornerRadius: 8)
                    .fill(.quaternary.opacity(selection == item ? 0.5 : 0))
                    .padding(.horizontal, 10)
            )
    }
}
