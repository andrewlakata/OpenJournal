import SwiftUI
import PhotosUI

/// Edits one entry in a single column as wide as the feed: title + tags (front
/// matter), a formatting toolbar, then the Markdown body.
/// Autosaves one second after the last change, when leaving the editor, and on quit.
struct EditorView: View {
    let url: URL

    @Environment(FileStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(FeedState.self) private var feed

    @State private var entry: Entry?
    @State private var tagsText = ""
    @State private var dirty = false
    @State private var saveTask: Task<Void, Never>?
    @State private var status = ""
    @State private var textController = EditorTextController()
    @State private var showPhotosPicker = false
    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var showDatePicker = false
    @State private var draftCreated = Date.now
    @FocusState private var titleFocused: Bool
    @FocusState private var tagsFocused: Bool
    /// Set once the file has been moved (new date, archived or restored); this
    /// view is then replaced or closed and must not write to the old path.
    @State private var relocated = false

    var body: some View {
        Group {
            if let binding = Binding($entry) {
                editor(binding)
            } else {
                ContentUnavailableView("Entry not found", systemImage: "doc.questionmark",
                                       description: Text(url.path))
            }
        }
        .onAppear(perform: load)
        .onDisappear(perform: left)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            Self.appIsTerminating = true
            saveNow()
        }
        .onChange(of: store.entries.first { $0.url == url.standardizedFileURL }?.tags) { oldTags, newTags in
            // Tags changed outside the editor (e.g. a bulk rename from the sidebar).
            // Adopt them unless the tags field was edited here meanwhile.
            guard let newTags, let current = entry?.tags, current == oldTags, newTags != current else { return }
            entry?.tags = newTags
            tagsText = newTags.joined(separator: ", ")
        }
        .onChange(of: store.entries.first { $0.url == url.standardizedFileURL }?.author) { _, newAuthor in
            // The author isn't edited here, so always take a rename from the sidebar.
            guard let newAuthor, newAuthor != entry?.author else { return }
            entry?.frontMatter.setString("author", newAuthor)
        }
        .onChange(of: store.entries.first { $0.url == url.standardizedFileURL }?.body) { _, diskBody in
            // The file changed on disk (e.g. edited elsewhere) and we have no unsaved edits: adopt it.
            guard !dirty, let diskBody, diskBody != entry?.body,
                  let fresh = store.entries.first(where: { $0.url == url.standardizedFileURL }) else { return }
            entry = fresh
            tagsText = fresh.tags.joined(separator: ", ")
        }
        .navigationTitle(entry?.displayTitle ?? url.lastPathComponent)
        .navigationSubtitle(status)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { feed.editing = nil } label: {
                    Label("Back to Feed", systemImage: "chevron.left")
                }
                .help(feed.reading == nil ? "Back to the feed (⌘[)" : "Back to the post (⌘[)")
                .keyboardShortcut("[", modifiers: .command)
            }
            ToolbarItemGroup {
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .help("Show in Finder")
                if entry?.isArchived == true {
                    Button(action: restore) {
                        Label("Restore", systemImage: "arrow.uturn.backward")
                    }
                    .help("Move back from the Archive to its date folder")
                } else {
                    Button(action: archive) {
                        Label("Archive", systemImage: "archivebox")
                    }
                    .help("Move this entry and its photos to the Archive (you can restore it later)")
                }
            }
        }
        .photosPicker(isPresented: $showPhotosPicker, selection: $pickedItems, maxSelectionCount: 0,
                      selectionBehavior: .ordered, matching: .any(of: [.images, .videos]),
                      preferredItemEncoding: .current)
        .onChange(of: pickedItems) { _, items in
            guard !items.isEmpty else { return }
            pickedItems = []
            Task { await addFromPhotos(items) }
        }
    }

    private func editor(_ entry: Binding<Entry>) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Title", text: entry.title)
                    .focused($titleFocused)
                    .textFieldStyle(.plain)
                    // Same as the feed's post titles: 24 pt semibold, in the post font.
                    .font(.system(size: 24, weight: .semibold, design: settings.postFont == .serif ? .serif : .default))
                TextField("Tags, comma separated", text: $tagsText)
                    .focused($tagsFocused)
                    .textFieldStyle(.plain)
                    .foregroundStyle(.secondary)
                    .onKeyPress(.tab) {
                        // Tab takes the first suggestion while a tag is being typed.
                        guard !currentTagFragment.isEmpty, let first = tagSuggestions.first else { return .ignored }
                        applyTagSuggestion(first)
                        return .handled
                    }
                if tagsFocused, !tagSuggestions.isEmpty {
                    tagSuggestionRow
                }
                HStack(spacing: 4) {
                    Text(entry.wrappedValue.author).foregroundStyle(.tertiary)
                    Text("·").foregroundStyle(.tertiary)
                    createdButton(entry)
                    Spacer()
                    Picker("Status", selection: entry.status) {
                        ForEach(EntryStatus.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .help("Drafts only show under Drafts; published entries show in the feed")
                }
                .font(.caption)
                formatBar
                    .padding(.top, 6)
            }
            // Same column as the feed: 640 wide, 28 a side, centred.
            .frame(maxWidth: ImageTextView.columnWidth)
            .padding(.horizontal, ImageTextView.sideMargin)
            .padding(.top, 32)      // title 40 pt from the top, as on a post page
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)

            Divider()   // separates the title, details and toolbar from the text

            MarkdownTextView(text: entry.body, controller: textController,
                             importMedia: importMedia, onAddFromPhotos: { showPhotosPicker = true },
                             baseDir: entry.wrappedValue.directory)
        }
        .background(Color(nsColor: .page))   // one colour with the text and the feed
        .onChange(of: entry.wrappedValue.title) { changed() }
        .onChange(of: entry.wrappedValue.body) { changed() }
        .onChange(of: entry.wrappedValue.status) { changed() }
        .onChange(of: tagsText) {
            let tags = tagsText.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#")) }
                .filter { !$0.isEmpty }
            if tags != self.entry?.tags { self.entry?.tags = tags; changed() }
        }
    }

    // MARK: Formatting toolbar

    /// Heading size, inline formatting, link, media, lists and quote; each edits
    /// the Markdown text.
    private var formatBar: some View {
        // The usual editor order: text style, inline formatting, insert (link,
        // media), then blocks (lists, quote).
        HStack(spacing: 2) {
            Menu {
                Button("Body Text") { textController.setHeading(0) }
                Divider()
                Button("Heading 1") { textController.setHeading(1) }
                Button("Heading 2") { textController.setHeading(2) }
                Button("Heading 3") { textController.setHeading(3) }
            } label: {
                Image(systemName: "textformat.size")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
            .padding(.horizontal, 6)
            .help("Heading size")
            barDivider
            FormatButton(systemImage: "bold", help: "Bold (⌘B)") { textController.toggleWrap("**") }
                .keyboardShortcut("b", modifiers: .command)
            FormatButton(systemImage: "italic", help: "Italic (⌘I)") { textController.toggleWrap("*") }
                .keyboardShortcut("i", modifiers: .command)
            FormatButton(systemImage: "strikethrough", help: "Strikethrough (⇧⌘X)") { textController.toggleWrap("~~") }
                .keyboardShortcut("x", modifiers: [.command, .shift])
            FormatButton(systemImage: "chevron.left.forwardslash.chevron.right", help: "Code (⌘E)") { textController.toggleWrap("`") }
                .keyboardShortcut("e", modifiers: .command)
            barDivider
            FormatButton(systemImage: "link", help: "Link (⌘K)") { textController.toggleLink() }
                .keyboardShortcut("k", modifiers: .command)
            // Click: Photos library. The arrow also offers files from Finder.
            Menu {
                Button("From Photos…") { openPhotosPicker() }
                Button("From Files…") { chooseMediaFiles() }
            } label: {
                Image(systemName: "photo.badge.plus")
            } primaryAction: {
                openPhotosPicker()
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
            .padding(.horizontal, 6)
            .help("Add photos, videos or audio (⇧⌘I)")
            barDivider
            FormatButton(systemImage: "list.bullet", help: "Bulleted list") { textController.toggleList(numbered: false) }
            FormatButton(systemImage: "list.number", help: "Numbered list") { textController.toggleList(numbered: true) }
            FormatButton(systemImage: "text.quote", help: "Quote") { textController.toggleQuote() }
            Spacer(minLength: 0)
        }
        .padding(4)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .background {
            // ⇧⌘I for the media button (a menu can't carry a shortcut itself).
            Button("Add Photos or Videos", action: openPhotosPicker)
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var barDivider: some View {
        Divider().frame(height: 16).padding(.horizontal, 4)
    }

    /// Picks photos, videos or audio from Finder, copies them next to the entry and links
    /// them at the cursor.
    private func chooseMediaFiles() {
        textController.rememberInsertionPoint()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = MediaTypes.addable
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Add"
        panel.message = "Choose photos, videos or audio to add to this entry."
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let names = importMedia(panel.urls.map { .file($0) })
        textController.insertMediaLinks(names)
    }

    // MARK: Tag suggestions

    /// What's being typed after the last comma (without a leading #).
    private var currentTagFragment: String { TagField.fragment(tagsText) }

    /// Tags already entered before the one being typed.
    private var enteredTags: [String] { TagField.entered(tagsText) }

    /// Tags used elsewhere in the journal (see `TagField.suggestions`).
    private var tagSuggestions: [String] {
        TagField.suggestions(from: store.entries, excluding: entry?.url, text: tagsText)
    }

    /// Replaces the tag being typed with `tag`, ready for the next one.
    private func applyTagSuggestion(_ tag: String) {
        tagsText = TagField.applying(tag, to: tagsText)
        tagsFocused = true   // keep typing the next tag
    }

    private var tagSuggestionRow: some View {
        HStack(spacing: 6) {
            ForEach(Array(tagSuggestions.enumerated()), id: \.element) { index, tag in
                Button { applyTagSuggestion(tag) } label: {
                    Text("#" + tag)
                        .font(.caption.monospaced())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
                .buttonStyle(.plain)
                .help(index == 0 && !currentTagFragment.isEmpty ? "Add #\(tag) (Tab)" : "Add #\(tag)")
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    // MARK: Created date

    /// Click the date to change when the entry was created (date and time).
    /// Picking only edits a draft; nothing is saved or moved until Save Changes.
    private func createdButton(_ entry: Binding<Entry>) -> some View {
        Button {
            draftCreated = entry.wrappedValue.created
            showDatePicker = true
        } label: {
            Text(entry.wrappedValue.created.formatted(date: .long, time: .shortened))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Change the date and time")
        .popover(isPresented: $showDatePicker, arrowEdge: .bottom) {
            let current = entry.wrappedValue.created
            let movesDay = !Calendar.current.isDate(draftCreated, inSameDayAs: current)
            VStack(alignment: .leading, spacing: 10) {
                DatePicker("Date", selection: $draftCreated, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                HStack {
                    DatePicker("Time", selection: $draftCreated, displayedComponents: .hourAndMinute)
                        .datePickerStyle(.field)
                    Spacer()
                    Button("Now") { draftCreated = .now }
                }
                if movesDay {
                    Text("Saving moves this entry and its photos to the \(draftCreated.formatted(date: .abbreviated, time: .omitted)) folder.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { showDatePicker = false }
                        .keyboardShortcut(.cancelAction)
                    Button("Save Changes") {
                        showDatePicker = false
                        saveCreated(draftCreated)
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draftCreated == current)
                }
            }
            .padding(14)
            .frame(width: 260)
        }
    }

    /// Applies a new created date, saves, and if the day changed moves the file
    /// (and its photos) to the matching day folder, then reopens it there.
    private func saveCreated(_ date: Date) {
        guard entry != nil else { return }
        entry?.frontMatter.setDate("created", date)
        changed()
        saveNow()
        guard !dirty, let saved = entry, store.needsRelocation(saved) else { return }  // save failed or same day
        do {
            let newURL = try store.relocate(saved)
            relocated = true
            feed.entryMoved(from: saved.url, to: newURL)
        } catch {
            EntryActions.showError("Couldn't move the entry to its new date folder: \(error.localizedDescription)")
        }
    }

    // MARK: Loading / saving

    private func load() {
        guard entry == nil, let e = store.entry(at: url) else { return }
        entry = e
        tagsText = e.tags.joined(separator: ", ")
        if feed.justCreated == url {
            feed.justCreated = nil
            // After this render, once the title field exists: start typing the title.
            DispatchQueue.main.async { titleFocused = true }
        }
    }

    /// Edits made by the user (not by loading) mark the entry dirty.
    private func changed() {
        guard let entry, let onDisk = store.entries.first(where: { $0.url == entry.url }) ?? store.entry(at: url),
              entry.body != onDisk.body || entry.frontMatter != onDisk.frontMatter else { return }
        dirty = true
        status = "Edited"
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        guard dirty, !relocated, let e = entry else { return }
        do {
            let saved = try store.save(e)
            // Keep the cursor-bound body; just pick up the new `updated` stamp.
            entry?.frontMatter = saved.frontMatter
            dirty = false
            status = "Saved \(Date.now.formatted(date: .omitted, time: .shortened))"
        } catch {
            status = "Save failed"
            EntryActions.showError("Couldn't save \(e.url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// Set on quit so closing windows then doesn't ask about blank entries.
    static var appIsTerminating = false

    /// The editor was left (Back, the sidebar, another entry, or the window
    /// closed): save, and if nothing was ever entered, ask whether to delete it
    /// or keep it as a draft.
    private func left() {
        saveNow()
        guard !relocated, !Self.appIsTerminating, let e = entry, e.isBlank, !e.isArchived else { return }
        let store = store
        // Ask once the editor has gone.
        DispatchQueue.main.async { EntryActions.askAboutBlankEntry(e, store: store) }
    }

    /// Saves, then moves the entry and its photos to `Archive/` and returns to the feed.
    private func archive() {
        saveNow()
        guard !dirty, let e = entry else { return }   // save failed: leave it alone
        do {
            try store.archive(e)
            relocated = true
            feed.entryMoved(from: e.url, to: nil)   // closes the editor and any reading view
        } catch {
            EntryActions.showError("Couldn't archive: \(error.localizedDescription)")
        }
    }

    /// Saves, moves the entry back to its date folder, and keeps editing it there.
    private func restore() {
        saveNow()
        guard !dirty, let e = entry else { return }
        do {
            let newURL = try store.restore(e)
            relocated = true
            feed.entryMoved(from: e.url, to: newURL)
        } catch {
            EntryActions.showError("Couldn't restore: \(error.localizedDescription)")
        }
    }

    // MARK: Photos & videos

    private func importMedia(_ media: [DroppedMedia]) -> [String] {
        guard let dir = entry?.directory else { return [] }
        var names: [String] = []
        for item in media {
            do {
                switch item {
                case .file(let src): names.append(try store.importImage(from: src, into: dir))
                case .data(let data, let ext): names.append(try store.writeImage(data: data, ext: ext, into: dir))
                }
            } catch {
                EntryActions.showError("Couldn't add \(item.displayName): \(error.localizedDescription)")
            }
        }
        return names
    }

    private func openPhotosPicker() {
        textController.rememberInsertionPoint()
        showPhotosPicker = true
    }

    /// Exports the picked items from Photos, copies them next to the entry and
    /// links them at the cursor where the picker was opened.
    private func addFromPhotos(_ items: [PhotosPickerItem]) async {
        status = items.count == 1 ? "Adding 1 item from Photos…" : "Adding \(items.count) items from Photos…"
        let (files, failures) = await PhotosImport.load(items)
        let names = importMedia(files.map { .file($0) })
        PhotosImport.cleanUp(files)
        textController.insertMediaLinks(names)
        status = failures == 0 ? "Added \(names.count) from Photos"
                               : "Added \(names.count); \(failures) couldn't be exported from Photos"
    }
}

/// An icon button for the formatting toolbar, with a soft highlight on hover.
private struct FormatButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(width: 28, height: 22)
                .contentShape(Rectangle())
                .background(hovering && isEnabled ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                            in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .foregroundStyle(isEnabled ? .primary : .tertiary)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

