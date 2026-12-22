import SwiftUI

/// Used both as the Settings window and as the first-run screen.
struct SettingsForm: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppUpdater.self) private var updater

    var body: some View {
        @Bindable var settings = settings
        @Bindable var updater = updater
        Form {
            Section {
                // A bordered field, like Latest shows, so it's clearly editable.
                HStack(alignment: .center, spacing: 6) {
                    Text("Your name")
                    Spacer()
                    TextField("Your name", text: $settings.authorName, prompt: Text("e.g. Sam"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 180)
                }
                Text("Stored on this Mac only. Used as the author of new entries.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Lock entries by other authors", isOn: $settings.lockOthersEntries)
                Text(settings.lockOthersEntries
                     ? "Entries written by someone else show a lock and can't be edited."
                     : "Anyone's entries can be edited on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Journal folder") {
                    HStack {
                        Text(settings.rootPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Not chosen")
                            .foregroundStyle(settings.rootPath == nil ? .secondary : .primary)
                            .lineLimit(1).truncationMode(.middle)
                        Button("Choose…") { settings.chooseRootFolder() }
                    }
                }
                Text("Pick the shared iCloud Drive (or Syncthing) folder. Entries are plain Markdown files in it.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Store entries in day folders", isOn: $settings.useDayFolders)
                Text(settings.useDayFolders
                     ? "New entries go in Year › Month › Day folders, e.g. 2026/11/25. Entries already in month folders stay where they are and still show."
                     : "New entries go straight in Year › Month folders, e.g. 2026/11. Entries already in day folders stay where they are and still show.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Picker("Post font", selection: $settings.postFont) {
                    ForEach(PostFont.allCases) { font in
                        Text(font.label).tag(font)
                    }
                }
                .pickerStyle(.segmented)
                Text("Used for post titles and text in the feed, single posts and the editor preview. Stored on this Mac only.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                // One centred row (LabeledContent lines things up by first baseline,
                // which left the number and "entries" at odd heights beside the stepper).
                HStack(alignment: .center, spacing: 6) {
                    Text("Latest shows")
                    Spacer()
                    TextField("Latest shows", value: $settings.latestCount, format: .number)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 56)
                    Stepper("Latest shows", value: $settings.latestCount, in: AppSettings.latestCountRange)
                        .labelsHidden()
                    Text(settings.latestCount == 1 ? "entry" : "entries")
                        .foregroundStyle(.secondary)
                }
                Text("How many of the newest entries the Latest feed shows (1–1000). Search always looks through everything.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")") {
                    Button("Check for Updates…") { updater.check() }.disabled(!updater.canCheck)
                }
                Toggle("Check automatically once a day", isOn: $updater.checksAutomatically)
                Text((updater.lastChecked.map { "Last checked \($0.formatted(date: .abbreviated, time: .shortened)). " } ?? "")
                     + "Updates come from open-journal.app. Nothing from your journal is ever sent.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct SettingsView: View {
    var body: some View {
        SettingsForm().frame(width: 480).fixedSize(horizontal: false, vertical: true)
    }
}

/// Shown when no journal is open (first launch, or after Close Journal).
struct FirstRunView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
                .padding(.bottom, 18)
            Text("Choose a folder for your journal")
                .font(.title2.weight(.semibold))
                .padding(.bottom, 8)
            Text("OpenJournal saves each entry as a Markdown file in dated folders.\nPick a folder or shared folder to start writing.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .padding(.bottom, 22)
            Button {
                settings.chooseRootFolder()
            } label: {
                Text("Choose Folder").padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)

            let recents = settings.otherRecentPaths
            if !recents.isEmpty {
                VStack(alignment: .leading, spacing: 6) {   // left-aligned list, centred as a block
                    Text("Recent Journals")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    ForEach(recents.prefix(4), id: \.self) { path in
                        Button {
                            settings.rootPath = path
                        } label: {
                            Label(AppSettings.displayName(path), systemImage: "folder")
                        }
                        .buttonStyle(.link)
                        .help(AppSettings.abbreviated(path))
                    }
                }
                .padding(.top, 32)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            HStack(spacing: 4) {
                Text("Writing as \(settings.authorName)")
                Text("·")
                Button("Change in Settings…") { openSettings() }
                    .buttonStyle(.link)
            }
            .font(.caption)
            .foregroundStyle(.tertiary)
            .padding(.bottom, 20)
        }
        .background(Color(nsColor: .page))   // same as the feed
    }
}
