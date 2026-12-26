import AppKit
import SwiftUI

/// Creates and shows the settings and onboarding windows. Because the app is LSUIElement
/// (no Dock icon), windows only come to the front after `NSApp.activate`.
@MainActor
final class WindowsController {
    private let model: AppViewModel
    /// Sparkle, for the About page and the menu's «Проверить обновления…».
    let updater: AppUpdater
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var reportWindow: NSWindow?

    init(model: AppViewModel, updater: AppUpdater) {
        self.model = model
        self.updater = updater
        model.bringOnboardingToFront = { [weak self] in self?.showOnboarding() }
        model.openProblemReport = { [weak self] origin in self?.showProblemReport(origin: origin) }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self] note in
            let closing = note.object as? NSWindow
            MainActor.assumeIsolated { self?.updateDockPresence(closing: closing) }
        }
    }

    private var closeObserver: (any NSObjectProtocol)?

    // MARK: Dock

    /// Menu-bar app by default (no Dock icon). While Settings or onboarding is open it behaves
    /// like a normal app: Dock icon, ⌘-Tab, a window you can find again — like most menu-bar
    /// utilities do. When the last window closes, it goes back to the menu bar only.
    private func updateDockPresence(closing: NSWindow? = nil) {
        let open = [settingsWindow, onboardingWindow, reportWindow].contains { window in
            guard let window, window !== closing else { return false }
            return window.isVisible || window.isMiniaturized
        }
        let policy: NSApplication.ActivationPolicy = open ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        if open { NSApp.activate(ignoringOtherApps: true) }
    }

    // MARK: Settings

    static let settingsSize = NSSize(width: 780, height: 640)

    func showSettings(tab: SettingsTab? = nil) {
        if settingsWindow == nil {
            let root = SettingsView(model: model, windows: self, initialTab: tab ?? .general)
            // Fixed size, like most settings windows: not resizable at all (no resize cursor, no zoom). The panes
            // are laid out for this width and scroll inside.
            let size = Self.settingsSize
            let window = makeWindow(size: size, minSize: size, resizable: false, root: root)
            window.title = String(localized: "Настройки Fenny")
            window.setFrameAutosaveName("FennySettingsWindow")
            settingsWindow = window
        }
        if let tab { SettingsSelection.shared.tab = tab }
        present(settingsWindow)
    }

    // MARK: Onboarding

    func showOnboarding() {
        if onboardingWindow == nil {
            let resume = model.takeOnboardingResumeStep().flatMap(OnboardingStep.init(rawValue:))
            let root = OnboardingView(model: model, initialStep: resume ?? .welcome) { [weak self] in
                self?.model.completeOnboarding()
                self?.onboardingWindow?.close()
            }
            let window = makeWindow(
                size: OnboardingView.windowSize,
                minSize: OnboardingView.windowSize,
                resizable: false,
                root: root
            )
            window.title = String(localized: "Добро пожаловать в Fenny")
            // Like fenny.app: always dark, whatever the system theme (shared controls resolve dark too).
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = NSColor(Site.canvas)
            onboardingWindow = window
        }
        present(onboardingWindow)
    }

    // MARK: Problem report

    /// «Сообщить о проблеме»: a fresh report each time the window opens; while it is open, the
    /// same one comes to the front.
    func showProblemReport(origin: ProblemReportOrigin) {
        if let reportWindow, reportWindow.isVisible {
            present(reportWindow)
            return
        }
        let session = ProblemReportSession(model: model, origin: origin)
        let window = makeWindow(
            size: NSSize(width: ProblemReportView.windowSize.width, height: ProblemReportView.windowSize.height),
            minSize: NSSize(width: ProblemReportView.windowSize.width, height: ProblemReportView.windowSize.height),
            resizable: false,
            root: ProblemReportView(session: session)
        )
        window.title = String(localized: "Сообщить о проблеме")
        reportWindow = window
        present(window)
    }

    // MARK: Helpers

    private func makeWindow(size: NSSize, minSize: NSSize, resizable: Bool, root: some View) -> NSWindow {
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        if resizable { style.insert(.resizable) }
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.minSize = minSize
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(Color.fennyBackground)
        let host = NSHostingController(
            rootView: root.frame(minWidth: minSize.width, minHeight: minSize.height)
        )
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(size)
        window.center()
        return window
    }

    private func present(_ window: NSWindow?) {
        guard let window else { return }
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
