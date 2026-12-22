import SwiftUI

extension NSColor {
    /// The page colour of rendered posts (`--bg` in the page CSS): white, or
    /// #1e1e1e in dark mode. Native views that sit beside a page use it too.
    static let page = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0x1e / 255.0, green: 0x1e / 255.0, blue: 0x1e / 255.0, alpha: 1) : .white
    }
}

struct ContentView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        if settings.isConfigured {
            FeedView()
        } else {
            FirstRunView()
        }
    }
}
