import SwiftUI
import FennyCore

/// The floating indicator: a small dark capsule, monochrome, deliberately quiet so it never pulls
/// attention from what the user is typing into. Live level bars while listening, a soft shimmer
/// while transcribing, one line of text for errors. Same look in light and dark mode (like system
/// HUDs). Appears with a plain fade; leaves by drawing in toward its center while fading.
/// The pill's size class. Everything is `.compact` except the moments the user should not miss, which get
/// `.emphasized`: a bigger capsule, type and button (see `HUDMetrics.for`).
struct HUDMetrics: Equatable {
    /// Capsule height.
    var height: CGFloat
    /// Gap between the capsule's edge and a control in it — the same on every side.
    var controlInset: CGFloat
    /// Message text («Отменено», «добавлено в словарь», a notice).
    var textSize: CGFloat
    /// Button titles («Вернуть», «Отменить»).
    var buttonTextSize: CGFloat
    /// The icon in «Вернуть» / «Отменить».
    var buttonIconSize: CGFloat
    var buttonIconSpacing: CGFloat
    var buttonLeading: CGFloat
    var buttonTrailing: CGFloat
    /// Inset of text (not a control) from the capsule's end.
    var textInset: CGFloat
    /// Between the message and its button.
    var spacing: CGFloat
    /// The book in «Fenny добавлено в словарь» and the gap after it.
    var wordIconSize: CGFloat
    var wordSpacing: CGFloat
    var messageMaxWidth: CGFloat

    /// Height of every control in the pill: whatever is left inside the inset.
    var controlSize: CGFloat { height - 2 * controlInset }

    static let compact = HUDMetrics(
        height: 32, controlInset: 6, textSize: 13, buttonTextSize: 13, buttonIconSize: 12, buttonIconSpacing: 4,
        buttonLeading: 8, buttonTrailing: 10, textInset: 12, spacing: 10,
        wordIconSize: 16, wordSpacing: 6, messageMaxWidth: 260)

    /// One step up from compact (32 → 40): clearly bigger for things to read and act on, without a jump.
    /// Same 6-pt control inset as compact.
    static let emphasized = HUDMetrics(
        height: 40, controlInset: 6, textSize: 14, buttonTextSize: 14, buttonIconSize: 13, buttonIconSpacing: 5,
        buttonLeading: 10, buttonTrailing: 12, textInset: 16, spacing: 11,
        wordIconSize: 18, wordSpacing: 7, messageMaxWidth: 300)

    /// The one place that decides the size class. To roll the emphasis back, return `.compact` here.
    /// Everything that tells the user something is emphasized: a cancel with «Вернуть», a learned word,
    /// errors and refusals. Live work (recording, transcribing) stays compact so it never gets in the way of typing.
    static func `for`(state: DictationState, noticeAction: HUDNoticeAction?) -> HUDMetrics {
        switch state {
        case .cancelled, .error:
            return .emphasized
        default:
            return .compact
        }
    }
}

struct HUDView: View {
    /// The compact pill's height (the onboarding illustration mirrors it).
    static let pillHeight: CGFloat = HUDMetrics.compact.height
    /// Gap between the capsule's edge and a control in the compact pill (hands-free × / ✓).
    static let controlInset: CGFloat = HUDMetrics.compact.controlInset
    /// Height of a control in the compact pill.
    static let controlSize: CGFloat = HUDMetrics.compact.controlSize

    var model: AppViewModel
    var presentation: HUDPresentation

    @State private var pillWidth: CGFloat = 84
    /// What was last on screen. While the pill leaves (state already `.idle`) it keeps showing this, so
    /// the width never changes under the exit — a placeholder of another width made the panel resize
    /// mid-collapse and the capsule jumped sideways.
    @State private var lastShown: Shown?

    /// Everything the pill draws from the model.
    private struct Shown: Equatable {
        var state: DictationState
        var action: HUDNoticeAction?
        var noticeCountdown: UndoCountdown?
        var undoCountdown: UndoCountdown?
    }

    private var live: Shown {
        Shown(state: model.dictationState, action: model.hudNoticeAction,
              noticeCountdown: model.hudNoticeCountdown, undoCountdown: model.undoCountdown)
    }

    private var shown: Shown {
        model.dictationState == .idle ? (lastShown ?? live) : live
    }

    /// Content swaps inside the pill: the old content is gone quickly, the new one comes in just after,
    /// while the capsule changes width — never two lines of text on top of each other.
    private static let swap = AnyTransition.asymmetric(
        insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.07)),
        removal: .opacity.animation(.easeOut(duration: 0.07)))

    /// Into the emphasized pill the capsule has further to grow: the new content waits until it has
    /// mostly opened, or the capsule's edge would wipe across «Вернуть».
    private static let swapIntoEmphasized = AnyTransition.asymmetric(
        insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.15)),
        removal: .opacity.animation(.easeOut(duration: 0.07)))

    private var swap: AnyTransition { metrics == .emphasized ? Self.swapIntoEmphasized : Self.swap }

    /// States with a control in the pill; the panel lets clicks through in every other state.
    static func acceptsClicks(in state: DictationState, noticeAction: HUDNoticeAction?) -> Bool {
        if case .error = state, noticeAction != nil { return true }
        return state == .recording(locked: true) || state == .cancelled
    }

    /// Size class of what is shown (also while it leaves, so the exit never changes size).
    private var metrics: HUDMetrics { HUDMetrics.for(state: shown.state, noticeAction: shown.action) }

    /// The capsule growing into (or back from) the emphasized size: a soft spring in; going back it waits until
    /// the old content has faded (the `swap` removal, 70 ms) before shrinking — shrinking at once clipped
    /// «Вернуть» for a couple of frames. 0.06 + 0.18 s ends before the panel shrinks behind it
    /// (HUDPanelController, 260 ms).
    private var metricsAnimation: Animation? {
        guard presentation.phase == .shown else { return nil }
        return metrics == .emphasized ? .spring(duration: 0.3, bounce: 0.1) : .easeOut(duration: 0.18).delay(0.06)
    }

    /// A notice with a button (a learned word + «Отменить»).
    private var hasNoticeAction: Bool {
        if case .error = shown.state { return shown.action != nil }
        return false
    }

    var body: some View {
        pill
            // Its own width, not the panel's: the panel is sized from the pill (HUDPanelController), so a
            // pill limited by the panel could never grow — long messages got cut off.
            .fixedSize(horizontal: true, vertical: false)
            .opacity(presentation.phase == .shown ? 1 : 0)
            // Reopening from the stub: the stub itself shows up quickly, then the capsule widens.
            .animation(.easeOut(duration: 0.1), value: stub)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // A change of size class takes this animation (inner, so it wins over the one below).
            .animation(metricsAnimation, value: metrics)
            // Content changes animate only while the pill is on screen. Coming from hidden, the new
            // content is in place at once and the controller fades the whole pill in (same entrance for
            // dictation and notices; a notice used to stretch out from the old width while appearing).
            .animation(presentation.phase == .shown ? .easeOut(duration: 0.18) : nil, value: shown.state)
            .onChange(of: live, initial: true) { _, new in
                if new.state != .idle { lastShown = new }
            }
            // Controls publish their hover hints here (HUDTooltip).
            .environment(presentation)
    }

    private var collapsing: Bool { presentation.phase == .collapsing }

    /// Waiting to reopen (`HUDPresentation.reopens`): the collapse's end state, so the entrance is the
    /// exit played backwards — the stub widens into the capsule, then the content fades in.
    private var stub: Bool { presentation.phase == .hidden && presentation.reopens }

    /// Before reopening the capsule is a small round stub; it opens by growing (not stretching), so its
    /// ends stay round all the way.
    private var stubSize: CGFloat { metrics.height * 0.8 }
    private static let openingSpring = Animation.spring(duration: 0.3, bounce: 0.1)

    /// While collapsing, the capsule closes in to a short stub (about its own height wide).
    private var shapeScale: CGSize {
        guard collapsing else { return CGSize(width: 1, height: 1) }
        return CGSize(width: min(1, metrics.height * 0.8 / max(pillWidth, 1)), height: 0.8)
    }

    private var pill: some View {
        content
            .opacity(collapsing || stub ? 0 : 1)
            // Reopening: the text comes in once the capsule has mostly opened.
            .animation(.easeOut(duration: 0.2).delay(0.12), value: stub)
            .scaleEffect(x: collapsing ? 0.3 : 1, y: 1)
            .frame(height: metrics.height)
            // A circular control sits concentric with the capsule end; bars and text keep the wider inset.
            .padding(.leading, shown.state == .recording(locked: true) ? metrics.controlInset : metrics.textInset)
            .padding(.trailing, shown.state == .recording(locked: true)
                     || shown.state == .cancelled || hasNoticeAction ? metrics.controlInset : metrics.textInset)
            // Reopening: what is already visible never spills past the opening capsule.
            .mask {
                OpeningCapsule(openness: stub ? 0 : 1, stubSize: stubSize)
                    .animation(Self.openingSpring, value: stub)
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: {
                pillWidth = $0.width
                // The panel is sized to the pill (no invisible area around it).
                presentation.pillWidth = $0.width
                presentation.pillHeight = $0.height
            }
            .background(
                ZStack {
                    OpeningCapsule(openness: stub ? 0 : 1, stubSize: stubSize)
                        // Solid near-black: nothing behind shows through (a translucent fill looked muddy on busy windows).
                        .fill(Color(white: 0.07))
                        .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
                    OpeningCapsule(openness: stub ? 0 : 1, stubSize: stubSize)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                }
                .animation(Self.openingSpring, value: stub)
                .scaleEffect(shapeScale)
            )
            // Mouse over the pill (the «Вернуть» countdown pauses, a notice stays): HUDPanelController
            // follows the pointer itself — SwiftUI hover never fires when the pill changes under a pointer
            // that is already there (× clicked, then «Вернуть» appears right below it).
            .contentShape(Capsule(style: .continuous))
    }

    @ViewBuilder
    private var content: some View {
        switch shown.state {
        case .recording(let locked):
            HStack(spacing: 8) {
                if locked {
                    // Hands-free: × on the left cancels like Esc (the audio stays for «Вернуть»).
                    RecordingButton(kind: .cancel) { model.cancelDictation() }
                        .transition(.opacity)
                }
                // Level ribbon (newest on the right): the voice level, 12 steps/s (RealBackend.bandsDidUpdate).
                WaveformView(levels: model.audioLevelHistory, barCount: 9, barWidth: 2.5, spacing: 2.5,
                             minHeight: 2.5, maxHeight: 18, tint: .white, listening: true,
                             floorLevel: 0.1, ceilingLevel: 0.7, curve: 1.6)
                if locked {
                    // ✓ on the right stops and inserts, like pressing the key again.
                    RecordingButton(kind: .done) { model.stopDictation() }
                        .transition(.opacity)
                }
            }
            .transition(swap)

        case .transcribing, .cleaning, .inserting:
            ShimmerBars()
                .transition(swap)

        case .error(let message):
            if case .undoLearnedWord(let learned)? = shown.action {
                LearnedWordNotice(learned: learned, countdown: shown.noticeCountdown, metrics: metrics,
                                  appeared: !stub) {
                    model.performHUDNoticeAction()
                }
                .transition(swap)
            } else {
                noticeContent(message)
                    .transition(swap)
            }

        case .cancelled:
            // Esc was pressed: the audio is still in memory for a moment. One click brings it back.
            HStack(spacing: metrics.spacing) {
                Text("Отменено")
                    .font(.system(size: metrics.textSize, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .lineLimit(1)
                    .fixedSize()
                UndoButton(metrics: metrics, countdown: shown.undoCountdown) { model.recoverCancelledDictation() }
            }
            .transition(swap)

        case .idle:
            // Keep a stable width while fading out.
            Color.clear.frame(width: 60)
        }
    }

    /// A one-line message.
    private func noticeContent(_ message: String) -> some View {
        HStack(spacing: metrics.spacing) {
            Text(message)
                .font(.system(size: metrics.textSize, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.92))
                .lineLimit(1)
                .frame(maxWidth: metrics.messageMaxWidth)
        }
    }
}

/// The pill's capsule, centered in its frame, from a round stub (`openness` 0) to the full pill (1). Grows
/// instead of stretching, so the ends stay round while it opens. At 1 it is exactly `Capsule(.continuous)`.
private struct OpeningCapsule: InsettableShape {
    var openness: CGFloat
    var stubSize: CGFloat
    var inset: CGFloat = 0

    var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let full = rect.insetBy(dx: inset, dy: inset)
        let stub = min(stubSize - 2 * inset, full.width, full.height)
        let width = max(0, stub + (full.width - stub) * openness)
        let height = max(0, stub + (full.height - stub) * openness)
        let shape = CGRect(x: full.midX - width / 2, y: full.midY - height / 2, width: width, height: height)
        return Capsule(style: .continuous).path(in: shape)
    }

    func inset(by amount: CGFloat) -> OpeningCapsule {
        var copy = self
        copy.inset += amount
        return copy
    }
}

/// A word just learned from the user's fix: «Fenny  добавлено в словарь  Отменить». The indicator itself
/// reopens to say it (same capsule, same insets as «Отменено  Вернуть»); «Отменить» is the «Вернуть»
/// capsule with the same draining ring.
private struct LearnedWordNotice: View {
    var learned: LearnedWord
    var countdown: UndoCountdown?
    var metrics: HUDMetrics
    /// False while the capsule is still the stub: the icon pops in as it opens.
    var appeared = true
    var undo: () -> Void

    var body: some View {
        HStack(spacing: metrics.spacing) {
            HStack(spacing: metrics.wordSpacing) {
                // Lighter than the word: a thin stroke (~1 pt), dimmed.
                FennyIcon(.book, size: metrics.wordIconSize, weight: 1.5)
                    .foregroundStyle(Color.white.opacity(0.7))
                    .frame(width: metrics.wordIconSize, height: metrics.wordIconSize)
                    .scaleEffect(appeared ? 1 : 0.6)
                    .animation(.spring(duration: 0.35, bounce: 0.45).delay(0.08), value: appeared)
                Text(verbatim: LearnedWord.shortened(learned.candidate.new))
                    .font(.system(size: metrics.textSize, weight: .semibold))
                    .foregroundStyle(Color.white)
                Text("добавлено в словарь")
                    .font(.system(size: metrics.textSize, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.6))
            }
            .lineLimit(1)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(learned.message)
            UndoButton(metrics: metrics, title: String(localized: "Отменить"), icon: .xmark,
                       countdown: countdown, action: undo)
        }
    }
}

/// Flat bars with a slow light sweep — "working on it" without dots or text.
private struct ShimmerBars: View {
    private let count = 9
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<count, id: \.self) { i in
                    let phase = (t * 1.4 - Double(i) * 0.12).truncatingRemainder(dividingBy: 1.6)
                    let glow = max(0, 1 - abs(phase - 0.4) * 2.2)
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.28 + 0.5 * glow))
                        .frame(width: 2.5, height: 2.5 + 3 * glow)
                }
            }
            .frame(height: 18)
        }
        .accessibilityLabel(String(localized: "Распознаю…"))
    }
}

/// Hands-free recording controls: × (dim circle, cancel) on the left, ✓ (white circle, insert) on
/// the right. Both brighten on hover. The panel only takes clicks while they are shown.
private struct RecordingButton: View {
    enum Kind { case cancel, done }
    static let size = HUDView.controlSize
    var kind: Kind
    var action: () -> Void
    @State private var hovering = false

    private var label: String {
        switch kind {
        case .cancel: String(localized: "Отменить запись")
        case .done: String(localized: "Закончить и вставить")
        }
    }

    var body: some View {
        Button(action: action) {
            // Same stroke (~1.75 pt) for both. × is drawn larger: its ink is 11 of 24 units against the check's 14, so at
            // equal sizes it looked smaller next to ✓.
            FennyIcon(kind == .cancel ? .xmark : .check, size: kind == .cancel ? 15 : 14,
                      weight: kind == .cancel ? 2.8 : 3)
                .foregroundStyle(kind == .cancel ? Color.white.opacity(hovering ? 1 : 0.9) : Color.black)
                .frame(width: Self.size, height: Self.size)
                .background(Circle().fill(kind == .cancel
                    ? Color.white.opacity(hovering ? 0.32 : 0.22)
                    : Color.white.opacity(hovering ? 1 : 0.9)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .hudTooltip(label)
        .accessibilityLabel(label)
    }
}

/// «Вернуть» in the HUD after Esc (also «Отменить» after a learned word): a small light capsule,
/// brightens on hover. A thin ring around the icon drains while the offer lasts.
private struct UndoButton: View {
    var metrics: HUDMetrics
    var title = String(localized: "Вернуть")
    var icon: FennyIconName = .paste
    var accessibility: String?
    var countdown: UndoCountdown?
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: metrics.buttonIconSpacing) {
                FennyIcon(icon, size: metrics.buttonIconSize)
                    .frame(width: metrics.buttonIconSize, height: metrics.buttonIconSize)
                Text(title)
                    .font(.system(size: metrics.buttonTextSize, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(Color.white.opacity(hovering ? 1 : 0.95))
            .padding(.leading, metrics.buttonLeading)
            .padding(.trailing, metrics.buttonTrailing)
            .frame(height: metrics.controlSize)
            .background(UndoCountdownFill(countdown: countdown, hovering: hovering))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(accessibility ?? (title == String(localized: "Вернуть")
            ? String(localized: "Вернуть отменённую запись") : title))
    }
}

/// How long «Вернуть» remains: the button's own fill, a lighter part that drains from right to left
/// over a dimmer base (one quiet cue instead of a ring squeezed next to the icon). Stands still while
/// the countdown is paused (mouse over the pill). With Reduce Motion it steps in eighths.
private struct UndoCountdownFill: View {
    var countdown: UndoCountdown?
    var hovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 0.25 : 1 / 60,
                                paused: countdown?.isPaused ?? true)) { context in
            let fraction = shownFraction(at: context.date)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous).fill(Color.white.opacity(hovering ? 0.16 : 0.1))
                    Rectangle()
                        .fill(Color.white.opacity(hovering ? 0.14 : 0.1))
                        .frame(width: proxy.size.width * fraction)
                }
                .clipShape(Capsule(style: .continuous))
            }
        }
        .accessibilityHidden(true)
    }

    private func shownFraction(at date: Date) -> Double {
        guard let countdown else { return 1 }
        let fraction = countdown.fraction(at: date)
        return reduceMotion ? (fraction * 8).rounded(.up) / 8 : fraction
    }
}
