import AppKit
import Observation
import SwiftUI

/// What the pointer is over in the HUD: the hint text and that control's frame in the HUD window
/// (SwiftUI global space: origin top-left of the window's content).
struct HUDTooltip: Equatable {
    var text: String
    var anchor: CGRect
}

extension View {
    /// A hint above the HUD pill while the pointer is over this control (HUDTooltipController draws it).
    func hudTooltip(_ text: String) -> some View {
        modifier(HUDTooltipModifier(text: text))
    }
}

private struct HUDTooltipModifier: ViewModifier {
    let text: String
    @Environment(HUDPresentation.self) private var presentation: HUDPresentation?
    @State private var frame: CGRect = .zero
    @State private var inside = false

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { newFrame in
                frame = newFrame
                if inside { publish() }
            }
            .onHover { hovering in
                inside = hovering
                publish()
            }
            .onDisappear {
                guard inside else { return }
                inside = false
                publish()
            }
    }

    private func publish() {
        guard let presentation else { return }
        if inside {
            let tooltip = HUDTooltip(text: text, anchor: frame)
            if presentation.tooltip != tooltip { presentation.tooltip = tooltip }
        } else if presentation.tooltip?.text == text {
            presentation.tooltip = nil
        }
    }
}

@MainActor
@Observable
final class HUDTooltipModel {
    var text = ""
    var visible = false
}

/// The hint itself: the HUD's own dark capsule, one line, rising into place.
struct HUDTooltipView: View {
    static let margin = EdgeInsets(top: 8, leading: 12, bottom: 12, trailing: 12)
    var model: HUDTooltipModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(model.text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.95))
            .lineLimit(1)
            .fixedSize()
            .contentTransition(.opacity)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(
                ZStack {
                    Capsule(style: .continuous)
                        .fill(Color(white: 0.07))
                        .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                }
            )
            .opacity(model.visible ? 1 : 0)
            .scaleEffect(model.visible || reduceMotion ? 1 : 0.94, anchor: .bottom)
            .offset(y: model.visible || reduceMotion ? 0 : 4)
            .padding(Self.margin)
            .accessibilityHidden(true) // the control itself carries the label
    }
}

/// A small click-through panel above the HUD pill for the hovered control's hint. Shows after a short
/// pause like macOS tooltips; moving to the next control while one is up switches at once.
@MainActor
final class HUDTooltipController {
    private let panel: HUDPanel
    private let model = HUDTooltipModel()
    private let host: NSHostingView<HUDTooltipView>
    private var showTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var lastHidden = Date.distantPast

    private static let showDelay: Duration = .milliseconds(350)
    /// Pointer moved on from a control whose hint was up a moment ago: no new pause.
    private static let switchWindow: TimeInterval = 0.4

    init() {
        panel = HUDPanel(contentRect: NSRect(x: 0, y: 0, width: 120, height: 48),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        host = NSHostingView(rootView: HUDTooltipView(model: model))
        // Reports its own size (fittingSize) so the panel is cut to the capsule; it never resizes the panel itself.
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = HostingContainer(host) // never the window's contentView itself (HostingContainer)
    }

    /// `bottomCenter`: where the capsule's bottom edge should sit, centered over the control (screen points).
    func show(_ text: String, bottomCenter: NSPoint, within visible: NSRect) {
        hideTask?.cancel()
        hideTask = nil
        showTask?.cancel()
        let immediate = model.visible || Date().timeIntervalSince(lastHidden) < Self.switchWindow
        showTask = Task { [weak self] in
            if !immediate { try? await Task.sleep(for: Self.showDelay) }
            guard !Task.isCancelled else { return }
            self?.present(text, bottomCenter: bottomCenter, within: visible)
        }
    }

    /// `immediately`: gone at once (a click changed the pill) — fading it out next to the pill's own
    /// transition made two things leave at the same moment.
    func hide(immediately: Bool = false) {
        showTask?.cancel()
        showTask = nil
        guard model.visible else { return }
        if immediately {
            hideTask?.cancel()
            hideTask = nil
            panel.orderOut(nil)
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { model.visible = false }
            lastHidden = .distantPast // the next hint waits for the usual pause again
            return
        }
        withAnimation(.easeOut(duration: 0.12)) { model.visible = false }
        lastHidden = Date()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, !self.model.visible else { return }
            self.panel.orderOut(nil)
        }
    }

    private func present(_ text: String, bottomCenter: NSPoint, within visible: NSRect) {
        let wasVisible = model.visible
        if wasVisible {
            withAnimation(.easeOut(duration: 0.12)) { model.text = text }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { model.text = text }
        }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let m = HUDTooltipView.margin
        // Centered over the control, kept on screen.
        var x = bottomCenter.x - size.width / 2
        x = min(max(x, visible.minX + 4 - m.leading), visible.maxX - 4 + m.trailing - size.width)
        let frame = NSRect(x: x, y: bottomCenter.y - m.bottom, width: size.width, height: size.height)
        if wasVisible, panel.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
            panel.orderFrontRegardless()
            withAnimation(.spring(duration: 0.22, bounce: 0.15)) { model.visible = true }
        }
    }
}
