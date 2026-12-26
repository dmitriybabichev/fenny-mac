import AppKit
import Observation
import SwiftUI
import FennyCore

/// Borderless, non-activating panel: never takes focus away from the app being typed into.
final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Shows the HUD pill near the bottom-center of the screen that has the mouse,
/// following `model.dictationState`. The SwiftUI content animates in/out; the panel
/// is ordered out only after the fade finished.
///
/// The panel is only as big as the pill plus room for its shadow: an invisible window larger than
/// the pill would catch clicks around it and make macOS's screenshot toolbar (⌘⇧5) move away from it.
/// It sits well above the bottom edge, clear of where that toolbar appears.
@MainActor
final class HUDPanelController {
    /// Room around the capsule for its shadow (radius 10, y 4).
    private static let shadowMargin = NSEdgeInsets(top: 12, left: 14, bottom: 18, right: 14)
    /// Pill bottom above the visible frame's bottom (above the Dock). 24 pt (was 44).
    private static let bottomInset: CGFloat = 24
    private static let initialPillWidth: CGFloat = 84

    private let model: AppViewModel
    private let presentation = HUDPresentation()
    private let panel: HUDPanel
    private let host: NSHostingView<HUDView>
    private var hideTask: Task<Void, Never>?
    private let tooltip = HUDTooltipController()

    init(model: AppViewModel) {
        self.model = model

        panel = HUDPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize(pillWidth: Self.initialPillWidth,
                                                                   pillHeight: HUDMetrics.compact.height)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        // After `isFloatingPanel`: setting it puts the panel back to the floating level (3), so the menu bar's
        // level set before it never took effect.
        panel.level = .statusBar
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none

        host = NSHostingView(rootView: HUDView(model: model, presentation: presentation))
        host.frame = NSRect(origin: .zero, size: Self.panelSize(pillWidth: Self.initialPillWidth,
                                                                pillHeight: HUDMetrics.compact.height))
        host.autoresizingMask = [.width, .height]
        host.sizingOptions = []
        panel.contentView = HostingContainer(host) // never the window's contentView itself (HostingContainer)

        observeState()
        observePillSize()
        observeTooltip()
    }

    // MARK: Hints over the controls

    private func observeTooltip() {
        withObservationTracking {
            _ = presentation.tooltip
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.tooltipDidChange()
                self?.observeTooltip()
            }
        }
    }

    /// Above the pill, centered over the hovered control. Only while the pill is up and takes clicks.
    private func tooltipDidChange() {
        guard let hint = presentation.tooltip, panel.isVisible, presentation.phase == .shown,
              !panel.ignoresMouseEvents else {
            tooltip.hide()
            return
        }
        let f = panel.frame
        // The pill is centered in the panel (HUDView); SwiftUI's global y runs down from the panel's top.
        let pillTop = f.midY + presentation.pillHeight / 2
        // Clear air between the pill and the hint: it never covers the indicator.
        let point = NSPoint(x: f.minX + hint.anchor.midX, y: pillTop + 8)
        let visible = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? f
        tooltip.show(hint.text, bottomCenter: point, within: visible)
    }

    /// The pill is centered in the panel (HUDView), with room for its shadow on every side.
    private static func panelSize(pillWidth: CGFloat, pillHeight: CGFloat) -> NSSize {
        NSSize(width: ceil(pillWidth) + shadowMargin.left + shadowMargin.right,
               height: ceil(pillHeight) + shadowMargin.top + shadowMargin.bottom)
    }

    private var shrinkTask: Task<Void, Never>?
    /// Center of the pill on screen (set when it is placed on a screen). The panel is always laid out
    /// around it, so resizing never drifts the pill: the emphasized pill (HUDMetrics) grows around the
    /// compact one's center — the same center the collapse and the reopening stub use.
    private var anchor: NSPoint?

    /// Follows the pill's size: grows at once (nothing gets clipped), shrinks once the size animation
    /// (≤ 0.22 s) is over. Resizes around the same center point.
    private func observePillSize() {
        withObservationTracking {
            _ = presentation.pillWidth
            _ = presentation.pillHeight
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.pillSizeDidChange()
                self?.observePillSize()
            }
        }
    }

    private func pillSizeDidChange() {
        let target = Self.panelSize(pillWidth: presentation.pillWidth, pillHeight: presentation.pillHeight)
        shrinkTask?.cancel()
        let current = panel.frame.size
        // Each dimension grows now; whatever has to shrink waits for the animation to end.
        let now = NSSize(width: max(current.width, target.width), height: max(current.height, target.height))
        resizePanel(to: now)
        if now != target {
            shrinkTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(260))
                guard !Task.isCancelled, let self else { return }
                self.resizePanel(to: Self.panelSize(pillWidth: self.presentation.pillWidth,
                                                    pillHeight: self.presentation.pillHeight))
            }
        }
    }

    private func resizePanel(to size: NSSize) {
        let old = panel.frame
        guard old.size != size else { return }
        let a = anchor ?? NSPoint(x: old.midX, y: old.midY)
        panel.setFrame(NSRect(x: a.x - size.width / 2, y: a.y - size.height / 2,
                              width: size.width, height: size.height), display: true)
    }

    private func observeState() {
        withObservationTracking {
            _ = model.dictationState
            _ = model.hudNoticeAction
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.stateDidChange()
                self?.observeState()
            }
        }
    }

    private var lastState: DictationState = .idle

    private func stateDidChange() {
        // Click-through everywhere except the hands-free stop button, «Вернуть» after a cancel and a notice's button.
        panel.ignoresMouseEvents = !HUDView.acceptsClicks(in: model.dictationState, noticeAction: model.hudNoticeAction)
        followPointerIfNeeded()
        // The controls change with the state (a click on × or ✓): their hint goes at once, before the pill
        // starts its own transition.
        presentation.tooltip = nil
        tooltip.hide(immediately: true)
        let state = model.dictationState
        defer { lastState = state }
        if state == .idle {
            hide()
        } else {
            // A new recording belongs on the screen the user is on now — also when the panel is still
            // fading out from the previous dictation or showing an error there.
            let newSession: Bool = if case .recording = state, !Self.isRecording(lastState) { true } else { false }
            show(reposition: newSession)
        }
    }

    // MARK: Pointer over the pill

    private var pointerTask: Task<Void, Never>?
    private var pointerInside = false

    /// While «Вернуть» or a notice with a button is up: is the pointer over the capsule? The «Вернуть»
    /// countdown pauses and a notice stays while it is. Polled (20×/s, only in these states) instead of
    /// SwiftUI hover, which never fires for a pointer that was already there when the pill changed — e.g.
    /// after clicking × the pointer sits right on «Вернуть» and the countdown kept running.
    private func followPointerIfNeeded() {
        let watches = model.dictationState == .cancelled || {
            if case .error = model.dictationState { return model.hudNoticeAction != nil }
            return false
        }()
        guard watches else {
            pointerTask?.cancel()
            pointerTask = nil
            pointerInside = false
            return
        }
        // A new state starts "outside": the first poll reports a pointer that is already there.
        pointerInside = false
        guard pointerTask == nil else { return }
        pointerTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.pollPointer()
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func pollPointer() {
        guard panel.isVisible, presentation.phase == .shown else { return }
        // The pill is centered in the panel; the panel may still be larger for a moment (it shrinks late).
        let f = panel.frame
        let size = NSSize(width: min(presentation.pillWidth, f.width), height: min(presentation.pillHeight, f.height))
        let pill = NSRect(x: f.midX - size.width / 2, y: f.midY - size.height / 2, width: size.width, height: size.height)
        let inside = NSMouseInRect(NSEvent.mouseLocation, pill, false)
        guard inside != pointerInside else { return }
        pointerInside = inside
        if model.dictationState == .cancelled {
            model.setUndoOfferPaused(inside)
        } else if model.hudNoticeHovered != inside {
            model.hudNoticeHovered = inside
        }
    }

    private static func isRecording(_ state: DictationState) -> Bool {
        if case .recording = state { return true }
        return false
    }

    private func show(reposition: Bool = false) {
        let wasHiding = hideTask != nil
        hideTask?.cancel()
        hideTask = nil
        if panel.isVisible, reposition || wasHiding {
            positionOnActiveScreen()
        }
        var orderedFront = false
        if !panel.isVisible {
            positionOnActiveScreen()
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            orderedFront = true
        }
        if reposition { logShow(orderedFront: orderedFront) }
        if presentation.phase != .shown, entranceTask == nil {
            // Every entrance starts with the panel already at the pill's final size. Without this the panel
            // came up at the previous pill's width (≈84 pt) and a wider notice showed clipped, then jumped
            // wide and stretched.
            fitPanelToContent()
            if presentation.phase == .hidden, reopens() {
                reopen()
                return
            }
            // Dictation and notices: one fade. Interrupted exit (new dictation during the
            // collapse): start over from a plain fade.
            withoutAnimation {
                presentation.reopens = false
                if presentation.phase != .hidden { presentation.phase = .hidden }
            }
            withAnimation(.easeOut(duration: 0.16)) { presentation.phase = .shown }
        }
    }

    /// One line per recording (states and geometry only), so a report shows where the pill was. With
    /// full-screen apps around, the pill could stay off screen until the user switched desktops.
    private func logShow(orderedFront: Bool) {
        let f = panel.frame
        let screen = panel.screen?.frame
        FennyLog.shared.info("HUD: show · ordered \(orderedFront ? "front" : "already") · "
            + "activeSpace \(panel.isOnActiveSpace ? "yes" : "no") · level \(panel.level.rawValue) · "
            + "frame \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height)) · "
            + "screen \(screen.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "none")")
    }

    private var entranceTask: Task<Void, Never>?

    /// A learned word is the indicator coming back to say something: it reopens from the collapse's stub
    /// (the exit backwards). Reduce Motion keeps the plain fade.
    private func reopens() -> Bool {
        guard case .undoLearnedWord? = model.hudNoticeAction else { return false }
        return !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// The stub is drawn first (invisible, at the final panel size), then the capsule opens from it.
    private func reopen() {
        withoutAnimation { presentation.reopens = true }
        host.layoutSubtreeIfNeeded()
        entranceTask = Task { [weak self] in
            // One frame for the stub (and the pill's measured width) to be in place before it animates.
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled, let self else { return }
            self.entranceTask = nil
            guard self.presentation.phase == .hidden else { return }
            if self.model.dictationState == .idle {
                self.panel.orderOut(nil)
                return
            }
            self.fitPanelToContent()
            // The view times each part (stub fade, spring, text, icon); this only flips the phase.
            withAnimation(.spring(duration: 0.3, bounce: 0.1)) { self.presentation.phase = .shown }
        }
    }

    private func withoutAnimation(_ body: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, body)
    }

    /// Exit: the pill draws in toward its center while fading — one simple motion.
    private func hide() {
        // Already leaving: a second idle update (the notice action cleared, say) must not cancel the exit,
        // or the transparent panel stays ordered in.
        if presentation.phase == .collapsing, hideTask != nil { return }
        hideTask?.cancel()
        if let entranceTask {
            // Gone before it opened: never shown, nothing to collapse.
            entranceTask.cancel()
            self.entranceTask = nil
            panel.orderOut(nil)
            withoutAnimation { presentation.reopens = false }
            return
        }
        guard presentation.phase == .shown else {
            if !panel.isVisible { presentation.phase = .hidden }
            return
        }
        withAnimation(.timingCurve(0.4, 0, 0.6, 1, duration: 0.24)) { presentation.phase = .collapsing }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, let self, self.model.dictationState == .idle else { return }
            self.panel.orderOut(nil)
            self.withoutAnimation {
                self.presentation.phase = .hidden
                self.presentation.reopens = false
            }
            self.hideTask = nil
        }
    }

    /// The pill's width for what the model shows now, measured before it is drawn (the reported
    /// `pillWidth` only catches up after the next render). Falls back to the last reported width.
    private func currentPillWidth() -> CGFloat {
        let fitting = host.fittingSize.width
        return (20...2000).contains(fitting) ? fitting : presentation.pillWidth
    }

    /// The pill's height for what the model shows now (the size class, HUDMetrics).
    private func currentPillHeight() -> CGFloat {
        HUDMetrics.for(state: model.dictationState, noticeAction: model.hudNoticeAction).height
    }

    private func fitPanelToContent() {
        shrinkTask?.cancel()
        resizePanel(to: Self.panelSize(pillWidth: currentPillWidth(), pillHeight: currentPillHeight()))
    }

    /// Bottom-center of the screen under the mouse (falls back to the main screen).
    private func positionOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let screen else { return }
        let visible = screen.visibleFrame
        var size = Self.panelSize(pillWidth: currentPillWidth(), pillHeight: currentPillHeight())
        // Already on screen (a new recording right after «Отменено»): never smaller than now — the old
        // content is still leaving at its size; `pillSizeDidChange` shrinks the panel afterwards.
        if panel.isVisible, presentation.phase == .shown {
            size.width = max(size.width, panel.frame.width)
            size.height = max(size.height, panel.frame.height)
        }
        // The compact pill's center, exactly where it has always been (its panel's bottom edge at
        // `bottomInset - shadowMargin.bottom`); an emphasized pill grows around it.
        let compactPanel = Self.panelSize(pillWidth: 0, pillHeight: HUDMetrics.compact.height)
        let a = NSPoint(x: visible.midX,
                        y: visible.minY + Self.bottomInset - Self.shadowMargin.bottom + compactPanel.height / 2)
        anchor = a
        panel.setFrame(NSRect(x: a.x - size.width / 2, y: a.y - size.height / 2,
                              width: size.width, height: size.height), display: false)
    }
}

/// Visibility flag the controller animates; separate from `dictationState` so the pill
/// can fade out while the state is already `.idle`.
@MainActor
@Observable
final class HUDPresentation {
    enum Phase { case hidden, shown, collapsing }
    var phase: Phase = .hidden
    /// The next entrance reopens from the collapsed stub instead of fading in (a learned word).
    var reopens = false
    /// Current capsule size (reported by HUDView); the panel is sized from it.
    var pillWidth: CGFloat = 84
    var pillHeight: CGFloat = HUDMetrics.compact.height
    /// The control under the pointer and its hint (HUDTooltipController draws it above the pill).
    var tooltip: HUDTooltip?
    var isVisible: Bool {
        get { phase == .shown }
        set { phase = newValue ? .shown : .hidden }
    }
}
