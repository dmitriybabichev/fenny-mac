import AppKit
import Combine
import Foundation
import FennyCore
import Sparkle

/// Sparkle 2 wrapper for the UI: the manual check and whether a check can start right now.
///
/// Network: Sparkle only GETs the appcast (`SUFeedURL`, an EdDSA-signed feed) and, when the user
/// installs an update, the archive it names. Automatic checks are always on, once a day: there is no
/// switch, `SUEnableAutomaticChecks = YES` keeps Sparkle from showing its own permission prompt, and
/// `start()` forces the setting back on in case an older version stored «off». Installing always asks
/// first. System profiling is off (`SUEnableSystemProfiling = NO`).
///
/// QA runs (snapshots, `-FennyTranscribeFile`, the mock backend, timed quits) never start Sparkle,
/// so they can't touch the network.
@MainActor
@Observable
final class AppUpdater: NSObject {
    /// Builds from source have no update feed (FENNY_UPDATE_FEED_URL is empty): the UI hides the check.
    static var hasFeed: Bool {
        !(Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? "").isEmpty
            || LaunchArguments.string("FennyUpdateFeedURL") != nil
    }

    /// False while a check / download / install session is running (or Sparkle isn't started).
    private(set) var canCheckForUpdates = false
    /// A scheduled check found an update the user hasn't looked at yet (menu bar app: Sparkle's
    /// window may open behind other apps, so the menu shows it too — Sparkle "gentle reminders").
    private(set) var hasPendingUpdate = false

    /// Once a day, as Sparkle's default; re-applied at start so no stored value can stretch it.
    private static let checkInterval: TimeInterval = 24 * 60 * 60

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var canCheckObservation: AnyCancellable?
    /// `-FennyUpdateFeedURL http://localhost:8000/appcast.xml`: command line only (local update
    /// tests); also runs one background check right at launch. The feed and the update must still be
    /// signed with our EdDSA key, so this can't install foreign code.
    @ObservationIgnored private let feedOverride = LaunchArguments.string("FennyUpdateFeedURL")

    /// `enabled: false` (QA runs) keeps Sparkle completely idle; the UI still renders.
    init(enabled: Bool) {
        super.init()
        guard enabled else {
            // Snapshots render the real-looking section; the button does nothing.
            canCheckForUpdates = true
            return
        }
        guard Self.hasFeed else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self,
                                                      userDriverDelegate: self)
        self.controller = controller
        canCheckObservation = controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                MainActor.assumeIsolated { self?.canCheckForUpdates = value }
            }
    }

    /// Starts the daily scheduler.
    func start() {
        guard let controller else { return }
        // Older versions had a switch: a stored `SUEnableAutomaticChecks = NO` (or a custom interval)
        // must not keep checks off. These setters write Sparkle's user defaults back.
        controller.updater.automaticallyChecksForUpdates = true
        controller.updater.updateCheckInterval = Self.checkInterval
        do {
            try controller.updater.start()
        } catch {
            FennyLog.shared.error("Updater did not start: \(ErrorCode.code(for: error))")
            return
        }
        if feedOverride != nil {
            controller.updater.checkForUpdatesInBackground()
        }
    }

    /// «Проверить обновления…»: Sparkle shows its own (localized) progress, result or error window.
    func checkForUpdates() {
        guard let controller else { return }
        // Menu bar app: bring Sparkle's window to the front instead of behind the user's apps.
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }
}

extension AppUpdater: SPUUpdaterDelegate {
    /// Never ask about automatic checks — they are always on.
    nonisolated func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool {
        false
    }

    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        MainActor.assumeIsolated { feedOverride }
    }

    // Local log only (Console / stderr), for checking update runs by hand.
    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        FennyLog.shared.info("Update found: \(item.displayVersionString) (\(item.versionString))")
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        FennyLog.shared.info("No update found")
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        FennyLog.shared.info("Update check ended: \(ErrorCode.code(for: error))")
    }
}

extension AppUpdater: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                               forUpdate update: SUAppcastItem,
                                                               state: SPUUserUpdateState) {
        let userInitiated = state.userInitiated
        MainActor.assumeIsolated {
            if !userInitiated { hasPendingUpdate = true }
        }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { hasPendingUpdate = false }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { hasPendingUpdate = false }
    }
}
