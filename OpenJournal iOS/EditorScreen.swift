import SwiftUI
import PhotosUI

/// Edits one entry: title and tags (front matter), author · date, Draft /
/// Published, then the Markdown body. The header scrolls with the text, and the
/// formatting bar sits on top of the keyboard while the body is being edited.
/// Autosaves a second after the last change, when leaving, and when the app
/// goes to the background.
struct EditorScreen: View {
    let url: URL

    @Environment(FileStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(FeedState.self) private var feed
    @Environment(Navigator.self) private var nav
    @Environment(\.scenePhase) private var scenePhase

    @State private var entry: Entry?
    @State private var tagsText = ""
    @State private var dirty = false
    @State private var saveTask: Task<Void, Never>?
    @State private var status = ""
    @State private var textController = EditorTextController()
    @State private var showPhotosPicker = false
    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var showFilePicker = false
    /// Very large files waiting for an answer before they're added.
    @State private var largeFiles: LargeFilesQuestion?
    /// Archiving or deleting, waiting for the user to confirm.
    @State private var confirming: Confirmation?
    private enum Confirmation { case archive, delete }
    @State private var showDatePicker = false
    @State private var draftCreated = Date.now
    /// A new entry starts with the cursor in the title.
    @State private var focusTitle = false
    /// Set once the file has been moved (new date, archived or restored); this
    /// screen is then replaced or closed and must not write to the old path.
    @State private var relocated = false

    var body: some View {
        Group {
            if let binding = Binding($entry) {
                editor(binding)
            } else {
                ContentUnavailableView("Entry not found", systemImage: "doc.questionmark",
                                       description: Text(url.lastPathComponent))
            }
        }
        .pageBackground()
        .navigationTitle(entry?.displayTitle ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .subtitle(status)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if entry?.isArchived == true {
                    Menu {
                        Button(action: restore) { Label("Restore to Folder", systemImage: "arrow.uturn.backward") }
                        Button(role: .destructive) { ask(.delete) } label: {
                            Label("Delete Permanently", systemImage: "trash")
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis")
                    }
                } else {
                    Button { ask(.archive) } label: { Label("Archive", systemImage: "archivebox") }
                }
            }
        }
        .onAppear(perform: load)
        .onDisappear(perform: left)
        .onChange(of: scenePhase) { _, phase in if phase != .active { saveNow() } }
        .onChange(of: store.entries.first { $0.url == url.standardizedFileURL }?.tags) { oldTags, newTags in
            // Tags changed outside the editor (e.g. a rename from the sidebar).
            // Adopt them unless the tags field was edited here meanwhile.
            guard let newTags, let current = entry?.tags, current == oldTags, newTags != current else { return }
            entry?.tags = newTags
            tagsText = newTags.joined(separator: ", ")
        }
        .onChange(of: store.entries.first { $0.url == url.standardizedFileURL }?.author) { _, newAuthor in
            guard let newAuthor, newAuthor != entry?.author else { return }
            entry?.frontMatter.setString("author", newAuthor)
        }
        .onChange(of: store.entries.first { $0.url == url.standardizedFileURL }?.body) { _, diskBody in
            // The file changed on disk (e.g. edited on the Mac) and there are no unsaved edits here: adopt it.
            guard !dirty, let diskBody, diskBody != entry?.body,
                  let fresh = store.entries.first(where: { $0.url == url.standardizedFileURL }) else { return }
            entry = fresh
            tagsText = fresh.tags.joined(separator: ", ")
        }
        .photosPicker(isPresented: $showPhotosPicker, selection: $pickedItems, maxSelectionCount: 0,
                      selectionBehavior: .ordered, matching: .any(of: [.images, .videos]),
                      preferredItemEncoding: .current)
        .onChange(of: pickedItems) { _, items in
            guard !items.isEmpty else { return }
            pickedItems = []
            Task { await addFromPhotos(items) }
        }
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: MediaTypes.addable,
                      allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { await addMedia(urls.map { .file($0) }) }
        }
        // Only the buttons answer: closing the alert may be reported before the button is.
        .alert(largeFiles?.files.title ?? "", isPresented: Binding(get: { largeFiles != nil }, set: { _ in }),
               presenting: largeFiles) { question in
            Button(question.files.declineLabel, role: .cancel) { answerLargeFiles(false) }
            Button("Add") { answerLargeFiles(true) }
        } message: { question in
            Text(question.files.message)
        }
        .alert(confirmTitle, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
               presenting: confirming) { action in
            Button("Cancel", role: .cancel) {}
            switch action {
            case .archive: Button("Move to Archive", action: archive)
            case .delete: Button("Delete", role: .destructive, action: deletePermanently)
            }
        } message: { action in
            Text(confirmMessage(action))
        }
        .sheet(isPresented: $showDatePicker) { datePicker }
    }

    private func editor(_ entry: Binding<Entry>) -> some View {
        let controller = textController
        let header = EditorHeader(entry: entry, tagsText: $tagsText, focusTitle: focusTitle,
                                  editDate: {
                                      draftCreated = entry.wrappedValue.created
                                      showDatePicker = true
                                  },
                                  startBody: { controller.textView?.becomeFirstResponder() },
                                  resized: { controller.textView?.setNeedsLayout() })
            .environment(store)
            .environment(settings)
        return MarkdownEditor(text: entry.body, controller: textController,
                              addMedia: { media in Task { await addMedia(media) } },
                              header: AnyView(header), accessory: AnyView(formatBar))
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
            .pageBackground()
            .onChange(of: entry.wrappedValue.title) { changed() }
            .onChange(of: entry.wrappedValue.body) { changed() }
            .onChange(of: entry.wrappedValue.status) { changed() }
            .onChange(of: tagsText) {
                let tags = TagField.tags(tagsText)
                if tags != self.entry?.tags { self.entry?.tags = tags; changed() }
            }
    }

    // MARK: Formatting bar

    /// Heading size, inline formatting, link, photos, lists and quote; each edits
    /// the Markdown text. Shown on top of the keyboard; scrolls sideways when it
    /// doesn't fit, with the hide-keyboard button always in reach.
    private var formatBar: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    Menu {
                        Button("Body Text") { textController.setHeading(0) }
                        Button("Heading 1") { textController.setHeading(1) }
                        Button("Heading 2") { textController.setHeading(2) }
                        Button("Heading 3") { textController.setHeading(3) }
                    } label: {
                        formatIcon("textformat.size")
                    }
                    .accessibilityLabel("Heading")
                    divider
                    formatButton("bold", "Bold") { textController.toggleWrap("**") }
                    formatButton("italic", "Italic") { textController.toggleWrap("*") }
                    formatButton("strikethrough", "Strikethrough") { textController.toggleWrap("~~") }
                    formatButton("chevron.left.forwardslash.chevron.right", "Code") { textController.toggleWrap("`") }
                    divider
                    formatButton("link", "Link") { textController.toggleLink() }
                    formatButton("photo.badge.plus", "Add from Photos", action: openPhotosPicker)
                    formatButton("doc.badge.plus", "Add Photo, Video or Audio Files", action: openFilePicker)
                    divider
                    formatButton("list.bullet", "Bulleted List") { textController.toggleList(numbered: false) }
                    formatButton("list.number", "Numbered List") { textController.toggleList(numbered: true) }
                    formatButton("text.quote", "Quote") { textController.toggleQuote() }
                }
                .padding(.horizontal, 6)
            }
            .frame(height: 44)
            .background(.regularMaterial, in: Capsule())
            Button(action: hideKeyboard) {
                Image(systemName: "keyboard.chevron.compact.down")
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .background(.regularMaterial, in: Circle())
            .accessibilityLabel("Hide Keyboard")
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    /// Narrow enough that the photo and file buttons both show on the smallest iPhones.
    private func formatIcon(_ systemImage: String) -> some View {
        Image(systemName: systemImage)
            .frame(width: 36, height: 44)
            .contentShape(Rectangle())
    }

    private func formatButton(_ systemImage: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { formatIcon(systemImage) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
    }

    private var divider: some View {
        Divider().frame(height: 18).padding(.horizontal, 2)
    }

    // MARK: Created date

    /// Change when the entry was created (date and time). Nothing is saved or
    /// moved until Save.
    private var datePicker: some View {
        let current = entry?.created ?? .now
        let movesDay = !Calendar.current.isDate(draftCreated, inSameDayAs: current)
        return NavigationStack {
            Form {
                DatePicker("Date", selection: $draftCreated, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                DatePicker("Time", selection: $draftCreated, displayedComponents: .hourAndMinute)
                Button("Now") { draftCreated = .now }
                if movesDay {
                    Text("Saving moves this entry and its photos to the \(draftCreated.formatted(date: .abbreviated, time: .omitted)) folder.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Date & Time")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showDatePicker = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        showDatePicker = false
                        saveCreated(draftCreated)
                    }
                    .disabled(draftCreated == current)
                }
            }
        }
        .presentationDetents([.large])
    }

    /// Applies a new created date, saves, and if the day changed moves the file
    /// (and its photos) to the matching day folder, then reopens it there.
    private func saveCreated(_ date: Date) {
        guard entry != nil else { return }
        entry?.frontMatter.setDate("created", date)
        changed()
        saveNow()
        guard !dirty, let saved = entry, store.needsRelocation(saved) else { return }   // save failed or same day
        do {
            let newURL = try store.relocate(saved)
            relocated = true
            nav.entryMoved(from: saved.url, to: newURL)
        } catch {
            AlertCenter.show("Couldn't move the entry to its new date folder: \(error.localizedDescription)")
        }
    }

    // MARK: Loading / saving

    private func load() {
        guard entry == nil, let e = store.entry(at: url) else { return }
        entry = e
        tagsText = e.tags.joined(separator: ", ")
        if feed.justCreated == url {
            feed.justCreated = nil
            focusTitle = true   // start typing the title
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
            entry?.frontMatter = saved.frontMatter   // pick up the new `updated` stamp
            dirty = false
            status = "Saved \(Date.now.formatted(date: .omitted, time: .shortened))"
        } catch {
            status = "Save failed"
            AlertCenter.show("Couldn't save \(e.url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// The editor was left: save, and if nothing was ever entered, ask whether to
    /// archive it or keep it as a draft.
    private func left() {
        answerLargeFiles(false)
        saveNow()
        guard !relocated, let e = entry, e.isBlank, !e.isArchived else { return }
        let nav = nav
        DispatchQueue.main.async { nav.blankEntry = e }   // once the editor has gone
    }

    // MARK: Archive, restore, delete

    /// Saves, then asks before archiving or deleting.
    private func ask(_ action: Confirmation) {
        saveNow()
        guard !dirty else { return }   // save failed: leave it alone
        confirming = action
    }

    private var confirmTitle: String {
        let name = "“\(entry?.displayTitle ?? "")”"
        return confirming == .delete ? "Permanently delete \(name)?" : "Move \(name) to the Archive?"
    }

    private func confirmMessage(_ action: Confirmation) -> String {
        guard action == .delete else { return "You can restore it from the Archive at any time." }
        let media = entry.map { store.mediaOnlyUsedBy($0).count } ?? 0
        return "This deletes the entry"
            + (media == 0 ? "" : " and \(media) \(media == 1 ? "media file" : "media files") only it uses")
            + " from the journal folder. This can’t be undone."
    }

    private func deletePermanently() {
        saveTask?.cancel()
        guard let e = entry else { return }
        do {
            try store.deletePermanently(e)
            relocated = true   // a late autosave must not write the file again
            nav.entryMoved(from: e.url, to: nil)
        } catch {
            AlertCenter.show("Couldn't delete: \(error.localizedDescription)")
        }
    }

    private func archive() {
        saveNow()
        guard !dirty, let e = entry else { return }   // save failed: leave it alone
        do {
            try store.archive(e)
            relocated = true
            nav.entryMoved(from: e.url, to: nil)
        } catch {
            AlertCenter.show("Couldn't archive: \(error.localizedDescription)")
        }
    }

    private func restore() {
        saveNow()
        guard !dirty, let e = entry else { return }
        do {
            let newURL = try store.restore(e)
            relocated = true
            nav.entryMoved(from: e.url, to: newURL)
        } catch {
            AlertCenter.show("Couldn't restore: \(error.localizedDescription)")
        }
    }

    // MARK: Photos & videos

    /// Copies media next to the entry, asking first about very large files, and
    /// links it at the cursor. Returns how many were added.
    @discardableResult
    private func addMedia(_ media: [DroppedMedia]) async -> Int {
        guard let dir = entry?.directory else { return 0 }
        var media = media
        if let large = LargeFiles(in: media, addingTo: dir) {
            let add = await withCheckedContinuation { largeFiles = LargeFilesQuestion(files: large, answer: $0) }
            if !add { media = large.others }
        }
        let names = importMedia(media)
        textController.insertMediaLinks(names)
        return names.count
    }

    /// Also called with "no" when the editor is left; does nothing if there's no question.
    private func answerLargeFiles(_ add: Bool) {
        guard let question = largeFiles else { return }
        largeFiles = nil
        question.answer.resume(returning: add)
    }

    private func importMedia(_ media: [DroppedMedia]) -> [String] {
        guard let dir = entry?.directory else { return [] }
        var names: [String] = []
        for item in media {
            do {
                switch item {
                case .file(let src):
                    // Files from the Files app need their own access while copying.
                    let scoped = src.startAccessingSecurityScopedResource()
                    defer { if scoped { src.stopAccessingSecurityScopedResource() } }
                    names.append(try store.importImage(from: src, into: dir))
                case .data(let data, let ext):
                    names.append(try store.writeImage(data: data, ext: ext, into: dir))
                }
            } catch {
                AlertCenter.show("Couldn't add \(item.displayName): \(error.localizedDescription)")
            }
        }
        return names
    }

    private func openPhotosPicker() {
        textController.rememberInsertionPoint()
        showPhotosPicker = true
    }

    private func openFilePicker() {
        textController.rememberInsertionPoint()
        showFilePicker = true
    }

    private func addFromPhotos(_ items: [PhotosPickerItem]) async {
        status = items.count == 1 ? "Adding 1 item from Photos…" : "Adding \(items.count) items from Photos…"
        let (files, failures) = await PhotosImport.load(items)
        let added = await addMedia(files.map { .file($0) })
        PhotosImport.cleanUp(files)
        status = added == 0 && failures == 0 ? "Nothing added"
            : failures == 0 ? "Added \(added) from Photos"
                            : "Added \(added); \(failures) couldn't be exported from Photos"
    }

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// The question about very large files, and who is waiting for the answer.
private struct LargeFilesQuestion {
    let files: LargeFiles
    let answer: CheckedContinuation<Bool, Never>
}

/// The part of the editor above the text: title, tags (with suggestions),
/// author · date and Draft / Published. Lives inside the text view so it
/// scrolls away with the page; fields grow instead of clipping.
private struct EditorHeader: View {
    @Binding var entry: Entry
    @Binding var tagsText: String
    let focusTitle: Bool
    let editDate: () -> Void
    /// Return in the tags field goes on to the text.
    let startBody: () -> Void
    /// The header's height changed (title wrapped, suggestions shown…).
    let resized: () -> Void

    @Environment(FileStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @FocusState private var focus: Field?
    private enum Field { case title, tags }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Title", text: $entry.title, axis: .vertical)
                    .focused($focus, equals: .title)
                    // Same as the posts' titles: 24 pt semibold, in the post font.
                    .font(.system(size: 24, weight: .semibold, design: settings.postFont == .serif ? .serif : .default))
                    .lineLimit(1...8)
                    .submitLabel(.next)
                    .onSubmit { focus = .tags }
                    .onChange(of: entry.title) { _, title in
                        // A title is one line: Return moves on to the tags.
                        guard title.contains("\n") else { return }
                        entry.title = title.replacingOccurrences(of: "\n", with: "")
                        focus = .tags
                    }
                    .padding(.vertical, 2)
                TextField("Tags, comma separated", text: $tagsText, axis: .vertical)
                    .focused($focus, equals: .tags)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .onSubmit(goToBody)
                    .onChange(of: tagsText) { _, text in
                        guard text.contains("\n") else { return }
                        tagsText = text.replacingOccurrences(of: "\n", with: "")
                        goToBody()
                    }
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 28)
                if focus == .tags, !suggestions.isEmpty {
                    suggestionRow
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        byline
                        Spacer(minLength: 0)
                        statusPicker
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        byline
                        statusPicker
                    }
                }
                .font(.footnote)
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 21)   // lines up with the text below
            .padding(.top, 16)
            .padding(.bottom, 14)
            Divider()
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in resized() }
        .onAppear {
            guard focusTitle else { return }
            DispatchQueue.main.async { focus = .title }
        }
    }

    /// Hands the keyboard to the text. SwiftUI's focus is let go first, or it
    /// takes the keyboard straight back for the tags field.
    private func goToBody() {
        focus = nil
        DispatchQueue.main.async { startBody() }
    }

    private var byline: some View {
        HStack(spacing: 4) {
            Text(entry.author).foregroundStyle(.tertiary)
            Text("·").foregroundStyle(.tertiary)
            Button(action: editDate) {
                Text(entry.created.formatted(date: .abbreviated, time: .shortened))
                    .padding(.vertical, 6)   // a finger-sized target
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .fixedSize()
    }

    private var statusPicker: some View {
        Picker("Status", selection: $entry.status) {
            ForEach(EntryStatus.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    private var suggestions: [String] {
        TagField.suggestions(from: store.entries, excluding: entry.url, text: tagsText)
    }

    private var suggestionRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(suggestions, id: \.self) { tag in
                    Button {
                        tagsText = TagField.applying(tag, to: tagsText)
                        focus = .tags
                    } label: {
                        Text("#" + tag)
                            .font(.footnote.monospaced())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(.quaternary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .foregroundStyle(.secondary)
    }
}
