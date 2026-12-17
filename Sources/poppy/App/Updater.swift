import AppKit
import Sparkle

/// Updates through Sparkle (DESIGN §12.4), only in a downloaded Poppy: release.sh adds the
/// feed and its public key to Info.plist. A build from install.sh or bundle.sh has neither
/// (and Poppy Dev never updates), so it's updated from source.
final class Updater: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    static var isAvailable: Bool {
        !AppVariant.isDev && Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil
    }

    private var controller: SPUStandardUpdaterController?
    /// A scheduled check found an update Sparkle showed in the background (Poppy never
    /// activates by itself): the menu item says so until it's handled.
    private var updateWaiting = false

    /// Automatic: checks hourly, downloads by itself, and installs (relaunching Poppy) once
    /// `isQuiet` says no agent is busy and no panel is open (DESIGN §12.4).
    private let automatic: Bool
    private let isQuiet: () -> Bool
    private var installNow: (() -> Void)?
    private var installTimer: Timer?
    static let checkInterval: TimeInterval = 3600
    static let quietPollInterval: TimeInterval = 30

    init(automatic: Bool, isQuiet: @escaping () -> Bool) {
        self.automatic = automatic
        self.isQuiet = isQuiet
        super.init()
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        if automatic {
            controller.updater.automaticallyChecksForUpdates = true
            controller.updater.automaticallyDownloadsUpdates = true
            controller.updater.updateCheckInterval = Self.checkInterval
        }
        controller.startUpdater()
        appLog("updater: started, automatic checks \(controller.updater.automaticallyChecksForUpdates ? "on" : "off"), "
            + "automatic install \(automatic ? "on" : "off")")
    }

    /// "Check for Updates…" in the Poppy menu (§7.10); "Update Available…" while one waits.
    func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: updateWaiting ? "Update Available…" : "Check for Updates…",
                              action: #selector(checkForUpdates), keyEquivalent: "")
        item.target = self
        item.isEnabled = controller?.updater.canCheckForUpdates ?? false
        return item
    }

    /// Sparkle's windows need Poppy active, as for the quit question (§4).
    @objc func checkForUpdates() {
        appLog("updater: checking")
        NSApp.activate()
        controller?.checkForUpdates(nil)
    }

    // MARK: SPUUpdaterDelegate

    /// A downloaded update waits for Poppy to quit; with automatic updates it installs as
    /// soon as it's quiet instead, since Poppy rarely quits.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        guard automatic else { return false }
        appLog("updater: \(item.displayVersionString) downloaded; installing when no agent is busy")
        installNow = immediateInstallHandler
        installTimer?.invalidate()
        let timer = Timer(timeInterval: Self.quietPollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.installIfQuiet() }
        }
        RunLoop.main.add(timer, forMode: .common)
        installTimer = timer
        installIfQuiet()
        return true
    }

    private func installIfQuiet() {
        guard let installNow, isQuiet() else { return }
        appLog("updater: installing and relaunching")
        installTimer?.invalidate()
        installTimer = nil
        self.installNow = nil
        installNow()
    }

    // MARK: SPUStandardUserDriverDelegate

    /// Poppy is a background app (`LSUIElement`), so a scheduled check's update is shown
    /// without taking focus, and the menu item points to it.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        appLog("updater: \(update.displayVersionString) available")
        if !state.userInitiated { updateWaiting = true }
    }

    func standardUserDriverWillFinishUpdateSession() {
        updateWaiting = false
    }
}
