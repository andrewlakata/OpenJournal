import AppKit
import Combine
import Observation
import Sparkle

/// App updates through Sparkle, the app's only network access: it reads the feed at
/// open-journal.app and downloads new versions from there. Nothing about the journal
/// or the user is sent. Debug builds never check.
@Observable
final class AppUpdater {
    /// False while a check or an install is already under way (and in Debug builds).
    private(set) var canCheck = false
    private(set) var lastChecked: Date?
    /// Whether the app checks by itself, the first time it's opened each day.
    var checksAutomatically: Bool {
        didSet { updater.automaticallyChecksForUpdates = checksAutomatically }
    }

    @ObservationIgnored private let controller: SPUStandardUpdaterController
    @ObservationIgnored private var observers: Set<AnyCancellable> = []
    private var updater: SPUUpdater { controller.updater }

    init() {
        #if DEBUG
        let start = false
        #else
        let start = true
        #endif
        controller = SPUStandardUpdaterController(startingUpdater: start, updaterDelegate: nil, userDriverDelegate: nil)
        checksAutomatically = controller.updater.automaticallyChecksForUpdates
        guard start else { return }
        updater.publisher(for: \.canCheckForUpdates)
            .sink { [weak self] in
                self?.canCheck = $0
                self?.lastChecked = self?.updater.lastUpdateCheckDate
            }
            .store(in: &observers)
        // Sent at launch too, and when a copy left open overnight is next used.
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.checkOncePerDay() }
            .store(in: &observers)
    }

    /// "Check for Updates…": always says what it found.
    func check() { controller.checkForUpdates(nil) }

    /// Quiet unless there's an update.
    private func checkOncePerDay() {
        guard updater.automaticallyChecksForUpdates, !updater.sessionInProgress else { return }
        if let last = updater.lastUpdateCheckDate, Calendar.current.isDateInToday(last) { return }
        updater.checkForUpdatesInBackground()
    }
}
