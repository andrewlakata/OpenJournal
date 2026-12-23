import SwiftUI
import UniformTypeIdentifiers

extension UIColor {
    /// The page colour of rendered posts (`--bg` in the page CSS): white, or
    /// #1e1e1e in dark mode. Native screens beside a page use it too.
    static let page = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0x1e / 255.0, green: 0x1e / 255.0, blue: 0x1e / 255.0, alpha: 1) : .white
    }
}

/// Shown when no journal is open (first launch, or after Close Journal).
struct WelcomeView: View {
    @Environment(AppSettings.self) private var settings
    @State private var choosing = false
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
                .padding(.bottom, 18)
            Text("Choose a folder for your journal")
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.bottom, 8)
            Text("OpenJournal saves each entry as a Markdown file in dated folders. Pick a folder or shared folder to start writing.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .padding(.bottom, 22)
            Button { choosing = true } label: {
                Text("Choose Folder").padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .folderPicker(isPresented: $choosing)

            let recents = settings.reopenableRecentPaths
            if !recents.isEmpty {
                VStack(alignment: .leading, spacing: 10) {   // left-aligned list, centred as a block
                    Text("Recent Journals")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    ForEach(recents.prefix(4), id: \.self) { path in
                        Button {
                            if !settings.reopenFolder(path) { AlertCenter.show("Couldn't open that folder. Choose it again.") }
                        } label: {
                            Label(AppSettings.displayName(path), systemImage: "folder")
                        }
                    }
                }
                .padding(.top, 32)
            }
            Spacer()
            if !settings.needsName {
                HStack(spacing: 4) {
                    Text("Writing as \(settings.authorName)")
                    Text("·")
                    Button("Change in Settings") { showSettings = true }
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .pageBackground()
        .sheet(isPresented: $showSettings) { SettingsScreen() }
        .errorAlert()
    }
}

/// Per-device settings, as a sheet from the feed.
struct SettingsScreen: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    /// The name when Settings opened, put back if the field is left empty.
    @State private var nameWhenOpened = ""

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Your name") {
                        TextField("Your name", text: $settings.authorName, prompt: Text("e.g. Sam"))
                            .multilineTextAlignment(.trailing)
                    }
                    Toggle("Lock entries by other authors", isOn: $settings.lockOthersEntries)
                } footer: {
                    Text("Stored on this device only. Your name is the author of new entries. "
                         + (settings.lockOthersEntries ? "Entries written by someone else show a lock and can't be edited."
                            : "Anyone's entries can be edited on this device."))
                }
                if settings.rootPath != nil {
                    Section {
                        LabeledContent("Journal folder", value: settings.rootPath.map(AppSettings.displayName) ?? "")
                        Button("Choose Another Folder…") { choosing = true }
                            .folderPicker(isPresented: $choosing) { dismiss() }
                        ForEach(settings.reopenableRecentPaths, id: \.self) { path in
                            Button {
                                settings.reopenFolder(path)
                                dismiss()
                            } label: {
                                Label(AppSettings.displayName(path), systemImage: "folder")
                            }
                        }
                        Button("Close Journal", role: .destructive) {
                            dismiss()
                            settings.closeJournal()
                        }
                        Toggle("Store entries in day folders", isOn: $settings.useDayFolders)
                    } header: {
                        Text("Journal")
                    } footer: {
                        Text(settings.useDayFolders
                             ? "New entries go in a folder for each day (YYYY/MM/DD). Existing entries stay where they are."
                             : "New entries go straight in the month folder (YYYY/MM). Existing entries stay where they are.")
                    }
                }
                Section {
                    Picker("Post font", selection: $settings.postFont) {
                        ForEach(PostFont.allCases) { Text($0.label).tag($0) }
                    }
                    Stepper(value: $settings.latestCount, in: AppSettings.latestCountRange) {
                        LabeledContent("Latest shows", value: "\(settings.latestCount) entries")
                    }
                } footer: {
                    Text("How many of the newest entries Latest shows. Search always looks through everything.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onAppear { nameWhenOpened = settings.authorName }
        .onDisappear {
            // A name can be cleared while retyping it; never leave it empty.
            let name = settings.authorName.trimmingCharacters(in: .whitespaces)
            settings.authorName = name.isEmpty ? nameWhenOpened : name
        }
    }
}

/// Asks for the author name when there isn't one yet (iOS has no account name to
/// start from). Names already in the journal are offered, so it matches the
/// other device exactly.
struct NamePrompt: View {
    @Environment(AppSettings.self) private var settings
    @Environment(FileStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var focused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    /// Authors of entries in this journal, most entries first.
    private var knownAuthors: [String] {
        var counts: [String: Int] = [:]
        for e in store.entries where !e.author.isEmpty && !AppSettings.placeholderNames.contains(e.author) {
            counts[e.author, default: 0] += 1
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Your name", text: $name, prompt: Text("e.g. Sam"))
                        .focused($focused)
                        .textContentType(.givenName)
                        .submitLabel(.done)
                        .onSubmit(save)
                } footer: {
                    Text("Your name is the author of the entries you write here, so you can tell "
                         + "whose is whose. Stored on this device only; change it any time in Settings.")
                }
                if !knownAuthors.isEmpty {
                    Section("Already in this journal") {
                        ForEach(knownAuthors, id: \.self) { author in
                            Button {
                                name = author
                                save()
                            } label: {
                                Label(author, systemImage: "person.crop.circle")
                            }
                        }
                    }
                }
            }
            .navigationTitle("What's your name?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: save).disabled(trimmed.isEmpty)
                }
            }
        }
        .interactiveDismissDisabled()
        .onAppear { focused = true }
    }

    private func save() {
        guard !trimmed.isEmpty else { return }
        settings.authorName = trimmed
        dismiss()
    }
}

extension View {
    /// The Files folder picker for choosing a journal folder.
    func folderPicker(isPresented: Binding<Bool>, onPicked: @escaping () -> Void = {}) -> some View {
        modifier(FolderPickerModifier(isPresented: isPresented, onPicked: onPicked))
    }

    /// The page colour, all the way to the edges of the screen and behind the keyboard
    /// and its formatting bar (a plain `background` stops above them, leaving black).
    func pageBackground() -> some View {
        background { Color(uiColor: .page).ignoresSafeArea() }
    }

    /// Shows `AlertCenter` messages.
    func errorAlert() -> some View { modifier(ErrorAlertModifier()) }
}

private struct FolderPickerModifier: ViewModifier {
    @Binding var isPresented: Bool
    let onPicked: () -> Void
    @Environment(AppSettings.self) private var settings

    func body(content: Content) -> some View {
        content.fileImporter(isPresented: $isPresented, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                settings.openPickedFolder(url)
                onPicked()
            case .failure(let error):
                AlertCenter.show("Couldn't open the folder: \(error.localizedDescription)")
            }
        }
    }
}

private struct ErrorAlertModifier: ViewModifier {
    @State private var alerts = AlertCenter.shared

    func body(content: Content) -> some View {
        content.alert("OpenJournal", isPresented: Binding(get: { alerts.message != nil },
                                                        set: { if !$0 { alerts.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alerts.message ?? "")
        }
    }
}
