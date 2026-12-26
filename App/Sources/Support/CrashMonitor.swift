import AppKit
import Foundation
import FennyCore
import SwiftUI

/// Notices at launch that the previous run ended unexpectedly (no clean-exit marker, or a new
/// `Fenny-*.ips`) and offers — once, non-blocking — to send a report. Nothing is sent without the
/// user opening the report window and choosing how to send it. With «Помогать улучшать Fenny» on,
/// new crash reports are also queued (sanitized) for the statistics upload.
@MainActor
final class CrashMonitor {
    private let tracker = SessionTracker()
    private var panel: NSPanel?
    private var sigterm: (any DispatchSourceSignal)?
    private var openReport: ((ProblemReportOrigin) -> Void)?

    /// Call once at launch (not for QA runs).
    func start(openReport: @escaping (ProblemReportOrigin) -> Void) {
        self.openReport = openReport
        let verdict = tracker.beginSession { since in
            CrashReportScanner.find(since: since, limit: 5)
        }
        FennyLog.shared.info("Launch: Fenny \(SystemInfo.appVersion) (\(SystemInfo.appBuild)), \(SystemInfo.macOSVersion), \(SystemInfo.modelIdentifier)")
        if verdict.previousSessionCrashed {
            FennyLog.shared.info("Previous session ended unexpectedly (\(verdict.newReports.count) new crash report(s))")
            TelemetryService.shared.queueCrashReports(verdict.newReports)
            // Let the menu bar item and the model load settle first.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.showPrompt()
            }
        }
        installSIGTERMHandler()
    }

    /// Normal quit (menu, logout, update, relaunch).
    func endSession() {
        tracker.endSession()
    }

    /// `kill`/launchd stop: quit the normal way so the session is marked clean.
    private func installSIGTERMHandler() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
        source.resume()
        sigterm = source
    }

    // MARK: Prompt

    func showPrompt() {
        guard panel == nil else { return }
        let view = CrashPromptView(
            onReport: { [weak self] in
                self?.dismissPrompt()
                self?.openReport?(.crash)
            },
            onDismiss: { [weak self] in self?.dismissPrompt() }
        )
        let host = NSHostingView(rootView: view)
        host.setFrameSize(host.fittingSize)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = HostingContainer(host) // never the window's contentView itself (HostingContainer)
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.maxX - host.fittingSize.width - 12,
                                         y: frame.maxY - host.fittingSize.height - 8))
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().alphaValue = 1 }
        self.panel = panel
    }

    private func dismissPrompt() {
        guard let panel else { return }
        self.panel = nil
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.18; panel.animator().alphaValue = 0 }) {
            MainActor.assumeIsolated { panel.orderOut(nil) }
        }
    }
}

/// «Fenny неожиданно закрылся» — small card in the top-right corner.
struct CrashPromptView: View {
    var onReport: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                IconTile(icon: .report, size: 32)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Fenny неожиданно закрылся")
                        .font(.fennyBodyMedium)
                        .foregroundStyle(Color.fennyText)
                    Text("Отправить отчёт? Вы увидите всё, что в нём, и сами выберете, как отправить.")
                        .font(.fennyCaption)
                        .foregroundStyle(Color.fennyTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // Buttons on their own row, at the trailing edge, the main one last (as in macOS alerts) —
            // under the text they left an empty gap on the right.
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(String(localized: "Не сейчас"), action: onDismiss)
                    .buttonStyle(SoftButtonStyle(compact: true))
                Button(String(localized: "Отправить отчёт…"), action: onReport)
                    .buttonStyle(AccentButtonStyle(compact: true))
            }
        }
        .frame(width: 300, alignment: .leading)
        .fennyCard(padding: 14)
        .padding(12) // room for the card shadow inside the borderless panel
    }
}
