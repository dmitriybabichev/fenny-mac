import AppKit
import Foundation
import FennyCore

/// Owns the HUD panel and decides what to show at launch (onboarding on first run).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let container = AppContainer.shared
    private var hud: HUDPanelController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let options = LaunchOptions.current
        #if FENNY_QA
        FennyLog.shared.info(LaunchArguments.qaBuildMarker)
        #endif

        switch options.appearance {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }

        if DebugSnapshots.runIfRequested(model: container.model, windows: container.windows) {
            return
        }

        hud = HUDPanelController(model: container.model)

        #if FENNY_QA
        // QA run from the command line: no first-run UI, just the pipeline and stdout.
        if TranscribeFileDebug.runIfRequested(backend: container.backend) {
            return
        }
        #endif
        // Opened straight from the DMG: offer to move into /Applications before anything else starts.
        if !container.isQARun, AppMover.offerIfNeeded() {
            return
        }
        // After the QA early-returns above. A no-op for QA runs (AppContainer passes enabled: false).
        container.updater.start()
        if !container.isQARun {
            container.crashMonitor.start { [weak container] origin in
                container?.windows.showProblemReport(origin: origin)
            }
        }

        // `-FennyQuitAfterSeconds 8`: exercise a normal launch + graceful quit unattended (QA builds).
        // `-FennySmokeTest 6`: the same on the mock backend, in every build (the release smoke test).
        let quitAfter = max(LaunchArguments.double("FennyQuitAfterSeconds"), QARun.smokeTestSeconds)
        if quitAfter > 0 {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(quitAfter))
                NSApp.terminate(nil)
            }
        }

        if let scenario = LaunchArguments.string("FennyHUDScenario") {
            container.mock?.runHUDScenarios(scenario == "all" ? MockBackend.hudScenarioNames
                                            : scenario.split(separator: ",").map(String.init))
        } else if options.demoHUD {
            container.mock?.startDemoLoop()
        }
        if options.showSettings {
            container.windows.showSettings()
        }
        if options.showOnboarding || !container.model.hasCompletedOnboarding {
            container.windows.showOnboarding()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Drop whatever is in flight so no half-finished dictation pastes into the user's app on the way out.
        container.backend.willTerminate()
        // After «Удалить Fenny»: write nothing back into the folders that were just removed.
        if !container.isQARun, !Uninstaller.inProgress {
            container.crashMonitor.endSession()
            FennyLog.shared.info("Quit")
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        Uninstaller.finalSweep()
        // Temporary files: the problem-report archive, a QA run's scratch folder.
        ProblemReportSession.removeTemporaryFiles()
        if let scratch = container.qaScratch { try? FileManager.default.removeItem(at: scratch) }
        QARun.removeDefaults()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { container.windows.showSettings() }
        return true
    }
}
