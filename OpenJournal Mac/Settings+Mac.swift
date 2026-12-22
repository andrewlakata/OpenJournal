import AppKit

extension AppSettings {
    /// "Andrew" for an account named "Andrew Lakata"; "Me" if the account has no name.
    static var suggestedAuthorName: String? {
        let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? "Me" : first
    }

    /// Saved names that were only ever a stand-in (none on the Mac).
    static var placeholderNames: Set<String> { [] }

    /// Shows an NSOpenPanel for choosing the journal root folder.
    func chooseRootFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Open Journal"
        panel.message = "Choose a journal folder (e.g. a shared folder in iCloud Drive)."
        if let rootURL { panel.directoryURL = rootURL.deletingLastPathComponent() }
        if panel.runModal() == .OK, let url = panel.url {
            rootPath = url.path
        }
    }
}
