import SwiftUI

/// The journal's filters: the open journal, Library (Latest, Drafts, Archive,
/// Sync Conflicts), Authors, Tags and By Date (years → months → days). Sections collapse
/// and can be moved up or down (press and hold a section title).
struct JournalSidebar: View {
    @Environment(AppSettings.self) private var settings
    @Environment(FileStore.self) private var store
    @Environment(FeedState.self) private var feed
    @Environment(Navigator.self) private var nav
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Binding var showSettings: Bool
    /// Called after picking a filter, so iPhone goes on to the feed.
    let onSelect: () -> Void

    // Remembered per device across launches (same keys as the Mac).
    @AppStorage("sidebar.libraryExpanded") private var libraryExpanded = true
    @AppStorage("sidebar.authorsExpanded") private var authorsExpanded = true
    @AppStorage("sidebar.tagsExpanded") private var tagsExpanded = true
    @AppStorage("sidebar.archiveExpanded") private var archiveExpanded = true
    @AppStorage("sidebar.sectionOrder") private var sectionOrderRaw = ""
    @AppStorage("sidebar.expandedYears") private var openYears = ""
    @AppStorage("sidebar.expandedMonths") private var openMonths = ""

    @State private var renaming: Rename?
    @State private var newName = ""
    @State private var confirmLegacyMove = false
    @State private var choosingFolder = false

    var body: some View {
        let data = SidebarData(store.entries)
        let visible = sectionOrder.filter { data.hasContent($0) }
        List {
            journalHeader
            ForEach(Array(visible.enumerated()), id: \.element) { index, section in
                Section(isExpanded: isExpanded(section)) {
                    rows(for: section, data)
                } header: {
                    Text(section.title)
                        .contextMenu {
                            Button("Move Up") { move(section, to: visible[index - 1]) }.disabled(index == 0)
                            Button("Move Down") { move(section, to: visible[index + 1]) }.disabled(index + 1 == visible.count)
                        }
                }
            }
            footer
        }
        .listStyle(.sidebar)
        .navigationTitle("OpenJournal")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showSettings = true } label: { Label("Settings", systemImage: "gear") }
            }
        }
        .refreshable { store.reload() }
        .alert(renaming?.title ?? "", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(renaming?.what ?? "", text: $newName)
                .textInputAutocapitalization(.never)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let r = renaming { finishRename(r) } }
        } message: {
            Text(renaming?.info ?? "")
        }
        .alert("Move entries out of the “journal” folder?", isPresented: $confirmLegacyMove) {
            Button("Cancel", role: .cancel) {}
            Button("Move") { moveOutOfLegacyFolder() }
        } message: {
            Text("Year folders now sit directly in the journal folder. This moves \(Self.entries(store.legacyEntryCount)) "
                 + "and their photos up one level, then removes the empty “journal” folder. "
                 + "Your partner’s devices will pick up the move through sync.")
        }
    }

    // MARK: Rows

    private var journalHeader: some View {
        Menu {
            Button("Choose Another Folder…") { choosingFolder = true }
            ForEach(settings.reopenableRecentPaths, id: \.self) { path in
                Button { settings.reopenFolder(path) } label: { Label(AppSettings.displayName(path), systemImage: "folder") }
            }
            Divider()
            Button("Close Journal", role: .destructive) { settings.closeJournal() }
        } label: {
            HStack {
                Label(settings.rootPath.map(AppSettings.displayName) ?? "No Journal", systemImage: "folder")
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)
        .folderPicker(isPresented: $choosingFolder)
    }

    @ViewBuilder
    private func rows(for section: SidebarSection, _ data: SidebarData) -> some View {
        switch section {
        case .library:
            row(.all) { Label("Latest", systemImage: "newspaper") }
            row(.drafts) { Label("Drafts", systemImage: "pencil") }.badge(data.drafts)
            row(.archived) { Label("Archive", systemImage: "archivebox") }.badge(data.archived)
            if data.conflicts > 0 {
                row(.conflicts) {
                    Label("Sync Conflicts (\(data.conflicts))", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
        case .authors:
            ForEach(data.authors, id: \.self) { author in
                row(.author(author)) { Label(author, systemImage: "person") }
                    .contextMenu { Button("Rename Author…") { startRenameAuthor(author) } }
            }
        case .tags:
            ForEach(data.tags, id: \.self) { tag in
                row(.tag(tag)) { Label(tag, systemImage: "number") }
                    .contextMenu { Button("Rename Tag…") { startRenameTag(tag) } }
            }
        case .archive:
            ForEach(data.dates.years, id: \.self) { year in
                let open = OpenRows.contains(year, in: openYears)
                dateRow(.year(year), String(year), level: 0, count: data.dates.count(year), open: open, showing: "months") {
                    openYears = OpenRows.toggle(year, in: openYears)
                }
                if open {
                    ForEach(data.dates.months(year), id: \.self) { month in
                        monthRows(year, month, data.dates)
                    }
                }
            }
        }
    }

    /// A month, and its days when it's open.
    @ViewBuilder private func monthRows(_ year: Int, _ month: Int, _ dates: DateCounts) -> some View {
        let key = year * 100 + month
        let open = OpenRows.contains(key, in: openMonths)
        dateRow(.month(year, month), DateFormatter().monthSymbols[month - 1], level: 1,
                count: dates.count(year, month), open: open, showing: "days") {
            openMonths = OpenRows.toggle(key, in: openMonths)
        }
        if open {
            ForEach(dates.days(year, month), id: \.self) { day in
                dateRow(.day(year, month, day), DateCounts.dayName(year, month, day), level: 2,
                        count: dates.count(year, month, day))
            }
        }
    }

    /// A By Date row: its name, how many entries it has, and an arrow that opens it
    /// (`toggle`; days have none, but keep its space so the counts line up).
    private func dateRow(_ item: SidebarItem, _ name: String, level: Int, count: Int, open: Bool = false,
                         showing: String = "", toggle: (() -> Void)? = nil) -> some View {
        HStack {
            row(item) {
                HStack {
                    Label(name, systemImage: "calendar").labelStyle(DateLabelStyle(level: level))
                    Spacer(minLength: 4)
                    Text(count, format: .number).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if let toggle {
                Button { withAnimation { toggle() } } label: {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(open ? "Hide \(showing)" : "Show \(showing)")
            } else {
                Color.clear.frame(width: 28, height: 28).accessibilityHidden(true)
            }
        }
    }

    /// A tappable filter row. On iPad, where the feed is beside the sidebar, the
    /// feed's filter is highlighted; on iPhone the two are never on screen together.
    private func row<Content: View>(_ item: SidebarItem, @ViewBuilder _ label: () -> Content) -> some View {
        Button {
            feed.selection = item
            nav.path = []
            onSelect()
        } label: {
            label().frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(sizeClass == .regular && feed.selection == item && nav.path.isEmpty
                           ? RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.18)).padding(.horizontal, 8)
                           : nil)
    }

    @ViewBuilder private var footer: some View {
        if loadingOlder || store.pendingDownloads > 0 || store.lastError != nil || store.legacyEntryCount > 0 {
            Section {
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
                    Button { confirmLegacyMove = true } label: {
                        Label("Move \(Self.entries(store.legacyEntryCount)) out of the old “journal” folder…",
                              systemImage: "folder.badge.gearshape")
                    }
                    .disabled(nav.path.contains { if case .editor = $0 { true } else { false } })
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    /// The feed is up but older years are still being read.
    private var loadingOlder: Bool { store.isLoaded && !store.isFullyLoaded }

    // MARK: Sections

    private var sectionOrder: [SidebarSection] {
        let saved = sectionOrderRaw.split(separator: ",").compactMap { SidebarSection(rawValue: String($0)) }
        var order: [SidebarSection] = []
        for s in saved where !order.contains(s) { order.append(s) }
        return order + SidebarSection.allCases.filter { !order.contains($0) }
    }

    private func move(_ section: SidebarSection, to target: SidebarSection) {
        var order = sectionOrder
        guard let from = order.firstIndex(of: section), let to = order.firstIndex(of: target) else { return }
        order.swapAt(from, to)
        withAnimation { sectionOrderRaw = order.map(\.rawValue).joined(separator: ",") }
    }

    private func isExpanded(_ section: SidebarSection) -> Binding<Bool> {
        switch section {
        case .library: return $libraryExpanded
        case .authors: return $authorsExpanded
        case .tags: return $tagsExpanded
        case .archive: return $archiveExpanded
        }
    }

    // MARK: Renaming

    private struct Rename {
        enum Kind { case tag, author }
        var kind: Kind
        var old: String
        var title: String
        var what: String
        var info: String
    }

    private func startRenameTag(_ old: String) {
        let count = store.entries.filter { $0.tags.contains { FileStore.sameName($0, old) } }.count
        newName = old
        renaming = Rename(kind: .tag, old: old, title: "Rename Tag “\(old)”", what: "Tag",
                          info: "This changes the tag in \(Self.entries(count)). If the new name is already a tag, the two are merged.")
    }

    private func startRenameAuthor(_ old: String) {
        let count = store.entries.filter { FileStore.sameName($0.author, old) }.count
        var info = "This changes the author of \(Self.entries(count)). Filenames stay the same."
        if FileStore.sameName(settings.authorName, old) { info += " Your name in Settings will change too, so new entries use it." }
        newName = old
        renaming = Rename(kind: .author, old: old, title: "Rename Author “\(old)”", what: "Name", info: info)
    }

    private func finishRename(_ r: Rename) {
        var name = newName.trimmingCharacters(in: .whitespaces)
        if r.kind == .tag { name = name.trimmingCharacters(in: CharacterSet(charactersIn: "#")).trimmingCharacters(in: .whitespaces) }
        guard !name.isEmpty, name != r.old else { return }
        if r.kind == .tag && name.contains(",") {
            AlertCenter.show("A tag can't contain a comma.")
            return
        }
        let result: FileStore.BulkResult
        switch r.kind {
        case .tag:
            result = store.renameTag(r.old, to: name)
            if case .tag(let selected)? = feed.selection, FileStore.sameName(selected, r.old) { feed.selection = .tag(name) }
        case .author:
            let isMe = FileStore.sameName(settings.authorName, r.old)
            result = store.renameAuthor(r.old, to: name)
            if isMe { settings.authorName = name }
            if case .author(let selected)? = feed.selection, FileStore.sameName(selected, r.old) { feed.selection = .author(name) }
        }
        if !result.failed.isEmpty {
            AlertCenter.show("Couldn't update \(result.failed.count) \(result.failed.count == 1 ? "file" : "files"): "
                             + result.failed.joined(separator: ", "))
        }
    }

    private func moveOutOfLegacyFolder() {
        let result = store.moveOutOfLegacyFolder()
        if !result.skippedDays.isEmpty {
            AlertCenter.show("Moved \(Self.entries(result.moved)). These days were left in “journal” because "
                             + "files with the same names already exist at the top level: "
                             + result.skippedDays.joined(separator: ", "))
        }
    }

    private static func entries(_ n: Int) -> String { "\(n) \(n == 1 ? "entry" : "entries")" }
}

/// Months and days sit under their year: the icon is hidden but keeps its space,
/// and days go a little further in.
private struct DateLabelStyle: LabelStyle {
    let level: Int

    func makeBody(configuration: Configuration) -> some View {
        Label {
            configuration.title.padding(.leading, level == 2 ? 14 : 0)
        } icon: {
            configuration.icon.opacity(level == 0 ? 1 : 0)
        }
    }
}
