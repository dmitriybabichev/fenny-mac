import SwiftUI
import FennyCore

// Asset-free, gently looping illustrations for onboarding. Every one is a pure function of a loop
// time `t` (nil = one static, meaningful frame for Reduce Motion and debug snapshots), so motion
// stays calm and predictable: eased fades and presses, no springs.

// MARK: - Clock & easing

/// Drives an illustration with a looping time in seconds; static frame under Reduce Motion.
struct LoopClock<Content: View>: View {
    var period: Double
    @ViewBuilder var content: (Double?) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotMode) private var snapshotMode
    @State private var start = Date()

    var body: some View {
        if reduceMotion || snapshotMode {
            content(nil)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                content(max(0, context.date.timeIntervalSince(start)).truncatingRemainder(dividingBy: period))
            }
        }
    }
}

enum Ease {
    /// Smoothstep of `x` clamped to 0...1.
    static func smooth(_ x: Double) -> Double {
        let c = min(max(x, 0), 1)
        return c * c * (3 - 2 * c)
    }

    /// 0 before `a`, eased to 1 at `b`.
    static func ramp(_ t: Double, _ a: Double, _ b: Double) -> Double { smooth((t - a) / (b - a)) }

    /// 0...1...0 breathing over `period`.
    static func breath(_ t: Double, period: Double) -> Double { (1 - cos(2 * .pi * t / period)) / 2 }
}

private extension Color {
    /// Side of a key cap (the part you see below its top face).
    static let keySide = Color(light: 0xE4E3DE, dark: 0x1B1B1A)
}

// MARK: - HUD mirror

/// The recording HUD exactly as it appears on screen (see HUDView): dark capsule, white bars.
struct HUDPillMirror: View {
    enum Content: Equatable {
        case idle
        case bars([Float])
        case shimmer(Double)
        case message(String)
    }

    var content: Content

    var body: some View {
        inner
            .frame(height: HUDView.pillHeight)
            .padding(.horizontal, 14)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.black)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
            )
    }

    @ViewBuilder
    private var inner: some View {
        switch content {
        case .idle:
            bars([]).opacity(0.45)
        case .bars(let levels):
            bars(levels)
        case .shimmer(let t):
            HStack(spacing: 2.5) {
                ForEach(0..<13, id: \.self) { i in
                    // Same sweep as the HUD's ShimmerBars; 1.2 s period so it loops seamlessly.
                    let phase = (t * 1.6 / 1.2 - Double(i) * 0.12 + 16).truncatingRemainder(dividingBy: 1.6)
                    let glow = max(0, 1 - abs(phase - 0.4) * 2.2)
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.28 + 0.5 * glow))
                        .frame(width: 2.5, height: 2.5 + 3 * glow)
                }
            }
            .frame(height: 18)
        case .message(let text):
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.92))
                .lineLimit(1)
                .frame(maxWidth: 260)
        }
    }

    private func bars(_ levels: [Float]) -> some View {
        WaveformView(levels: levels, barCount: 13, barWidth: 2.5, spacing: 2.5,
                     minHeight: 2.5, maxHeight: 18, tint: .white)
    }
}

// MARK: - Key cap

/// A physical-looking key: top face over a darker side; `pressed` sinks it.
struct KeyCapArt: View {
    enum Face { case fn, glyph(String) }

    var face: Face
    var size: CGFloat = 88
    /// 0 = up, 1 = fully down.
    var pressed: Double = 0
    var tint: Color = Site.accent

    private var depth: CGFloat { size * 0.07 }
    private var radius: CGFloat { size * 0.2 }

    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Site.keySide)
                .frame(width: size, height: size)
                .offset(y: depth)
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Site.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(pressed > 0.01 ? tint.opacity(0.6 * pressed) : Site.line,
                                      lineWidth: 1.2)
                )
                .overlay(label.foregroundStyle(labelColor))
                .frame(width: size, height: size)
                .offset(y: depth * CGFloat(pressed))
        }
        .frame(width: size, height: size + depth, alignment: .top)
        .accessibilityHidden(true)
    }

    private var labelColor: Color { pressed > 0.5 ? tint : Site.fg }

    @ViewBuilder
    private var label: some View {
        switch face {
        case .fn:
            VStack {
                HStack {
                    Spacer()
                    Text(verbatim: "fn")
                }
                Spacer()
                HStack {
                    FennyIcon(.globe, size: size * 0.22)
                    Spacer()
                }
            }
            .font(.system(size: size * 0.2, weight: .medium, design: .rounded))
            .padding(size * 0.15)
        case .glyph(let glyph):
            Text(verbatim: glyph)
                .font(.system(size: size * 0.36, weight: .medium, design: .rounded))
        }
    }
}

// MARK: - 1. Welcome: press fn → HUD listens → text lands at the cursor

struct WelcomeArt: View {
    private static let period = 8.0

    var body: some View {
        LoopClock(period: Self.period) { t in
            frame(t)
        }
        .accessibilityHidden(true)
    }

    private func frame(_ t: Double?) -> some View {
        let sample = String(localized: "Сделай рефакторинг useEffect и закоммить в main")
        let press: Double
        let hud: Double
        let pill: HUDPillMirror.Content
        let typed: Int
        let textOpacity: Double
        let caret: Double
        if let t {
            press = Ease.ramp(t, 0.8, 1.0) * (1 - Ease.ramp(t, 3.4, 3.6))
            hud = Ease.ramp(t, 0.9, 1.2) * (1 - Ease.ramp(t, 4.4, 4.7))
            pill = t < 3.6 ? .bars(Self.levels(t)) : .shimmer(t)
            typed = Int((Double(sample.count) * min(max((t - 4.5) / 1.4, 0), 1)).rounded())
            textOpacity = 1 - Ease.ramp(t, 7.3, 7.8)
            let typing = t > 4.5 && t < 5.9
            caret = typing ? 1 : (sin(t * 2 * .pi / 1.1) > -0.2 ? 1 : 0)
        } else {
            press = 1; hud = 1; pill = .bars(Self.levels(2.1)); typed = sample.count; textOpacity = 1; caret = 1
        }

        return HStack(alignment: .center, spacing: 44) {
            KeyCapArt(face: .fn, size: 96, pressed: press)
            VStack(spacing: 26) {
                MockTextWindow(text: String(sample.prefix(typed)), textOpacity: textOpacity, caret: caret)
                HUDPillMirror(content: pill)
                    .scaleEffect(1.3)
                    .opacity(hud)
                    .frame(height: 48)
            }
        }
        .offset(y: 8)
    }

    /// Speech-like levels that scroll right to left like the live HUD.
    static func levels(_ t: Double) -> [Float] {
        (0..<13).map { i in
            let x = t * 5 - Double(12 - i) * 0.45
            let envelope = 0.55 + 0.45 * sin(x * 0.37)
            return Float(0.25 + 0.65 * abs(sin(x * 1.3)) * envelope)
        }
    }
}

/// A tiny window with a text line and a blinking caret.
private struct MockTextWindow: View {
    var text: String
    var textOpacity: Double
    var caret: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(Site.line).frame(width: 8, height: 8)
                }
            }
            (Text(text).foregroundColor(Site.fg.opacity(textOpacity))
                + Text(verbatim: "|").foregroundColor(Site.fg.opacity(caret)).fontWeight(.light))
                .font(.system(size: 15))
                .lineSpacing(3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(16)
        .frame(width: 340, height: 112)
        .siteCard()
    }
}

// MARK: - 2. Permissions: tiles that check off as macOS grants them

struct PermissionsArt: View {
    var permissions: PermissionsState
    var current: PermissionKind?

    var body: some View {
        LoopClock(period: 2.6) { t in
            let pulse = t.map { Ease.breath($0, period: 2.6) } ?? 0.5
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(PermissionKind.userFacing.enumerated()), id: \.element) { index, kind in
                    if index > 0 {
                        Capsule()
                            .fill(permissions[PermissionKind.userFacing[index - 1]] == .granted
                                  ? Site.lineStrong : Site.line)
                            .frame(width: 36, height: 2)
                            .padding(.top, 45)
                    }
                    PermissionTile(kind: kind, status: permissions[kind], isCurrent: kind == current, pulse: pulse)
                }
            }
        }
        .animation(.easeInOut(duration: 0.4), value: permissions)
        .animation(.easeInOut(duration: 0.4), value: current)
        .offset(y: 6)
    }
}

private struct PermissionTile: View {
    var kind: PermissionKind
    var status: PermissionStatus
    var isCurrent: Bool
    var pulse: Double

    private let size: CGFloat = 92
    private var granted: Bool { status == .granted }

    var body: some View {
        VStack(spacing: 14) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(background)
                    .overlay(
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .strokeBorder(stroke, lineWidth: isCurrent && !granted ? 1.5 : 1)
                    )
                    .overlay(
                        FennyIcon(kind.icon, size: 44)
                            .foregroundStyle(tint)
                    )
                    .frame(width: size, height: size)
                if granted {
                    FennyIcon(.check, size: 15, weight: 3)
                        .foregroundStyle(Site.canvas)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Site.success))
                        .overlay(Circle().strokeBorder(Site.canvas, lineWidth: 3))
                        .offset(x: 9, y: -9)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .frame(width: size, height: size)
            Text(kind.title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(granted || isCurrent ? Site.fg : Site.muted)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 132)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(kind.title): \(status.title)"))
    }

    private var tint: Color {
        if granted { return Site.fg }
        return isCurrent ? Site.fg : Site.subtle
    }

    private var background: Color {
        if granted { return Site.surface }
        return isCurrent ? Site.surface2 : Site.surface
    }

    private var stroke: Color {
        if granted { return Site.lineStrong }
        return isCurrent ? Site.fg.opacity(0.35 + 0.4 * pulse) : Site.line
    }
}

// MARK: - 4. Models: a download ring bound to the real progress

struct ModelsArt: View {
    enum Phase: Equatable {
        case waiting
        case downloading(Double)
        case preparing
        case ready
        case failed
    }

    var phase: Phase

    private let size: CGFloat = 148

    var body: some View {
        LoopClock(period: 3.2) { t in
            ring(t)
        }
        .animation(.easeInOut(duration: 0.4), value: phase)
        .accessibilityHidden(true)
        .offset(y: 4)
    }

    private func ring(_ t: Double?) -> some View {
        return ZStack {
            Circle()
                .fill(Site.surface)
            Circle()
                .stroke(trackColor, lineWidth: 10)
                .padding(14)
            arc(t)
                .padding(14)
            center(t)
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private func arc(_ t: Double?) -> some View {
        switch phase {
        case .downloading(let progress):
            Circle()
                .trim(from: 0, to: max(0.02, progress))
                .stroke(Site.fg, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.3), value: progress)
        case .preparing:
            Circle()
                .trim(from: 0, to: 0.22)
                .stroke(Site.fg2, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90 + 360 * (t ?? 0.4) / 1.6))
        case .ready:
            Circle().stroke(Site.fg, lineWidth: 10)
        case .waiting, .failed:
            EmptyView()
        }
    }

    @ViewBuilder
    private func center(_ t: Double?) -> some View {
        switch phase {
        case .downloading(let progress):
            VStack(spacing: 2) {
                FennyIcon(.arrowDown, size: 20)
                    .foregroundStyle(Site.fg2)
                    .offset(y: -3 + 6 * Ease.breath(t ?? 0, period: 1.6))
                Text(verbatim: "\(Int((progress * 100).rounded()))%")
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Site.fg)
                    .contentTransition(.numericText())
            }
        case .waiting:
            FennyIcon(.arrowDown, size: 48)
                .foregroundStyle(Site.fg)
                .offset(y: -3 + 6 * Ease.breath(t ?? 0, period: 1.6))
        case .preparing:
            FennyIcon(.chip, size: 46)
                .foregroundStyle(Site.fg2)
        case .ready:
            FennyIcon(.check, size: 54)
                .foregroundStyle(Site.fg)
        case .failed:
            FennyIcon(.warning, size: 46)
                .foregroundStyle(Site.danger)
        }
    }

    private var trackColor: Color {
        switch phase {
        case .ready: Site.surface2
        case .preparing: Site.surface2
        case .failed: Site.surface2
        default: Site.surface2
        }
    }
}

// MARK: - 5. Practice: the real HUD, live

struct PracticeArt: View {
    var model: AppViewModel

    var body: some View {
        LoopClock(period: 4.8) { t in
            HStack(spacing: 48) {
                KeyCapArt(face: keyFace, size: 96, pressed: model.isRecording ? 1 : 0)
                HUDPillMirror(content: pill(t))
                    .scaleEffect(1.4)
                    .frame(width: 150, height: 56)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: model.isRecording)
        .animation(.easeOut(duration: 0.18), value: model.dictationState)
        .accessibilityHidden(true)
        .offset(y: 8)
    }

    private var keyFace: KeyCapArt.Face {
        model.settings.hotkey == .fn ? .fn : .glyph(model.settings.hotkey.glyph)
    }

    private func pill(_ t: Double?) -> HUDPillMirror.Content {
        switch model.dictationState {
        case .recording: .bars(model.audioLevelHistory)
        case .transcribing, .cleaning, .inserting: .shimmer(t ?? 0.3)
        case .error(let message): .message(message)
        case .cancelled: .message(String(localized: "Отменено"))
        case .idle: .idle
        }
    }
}

// MARK: - 6. Help improve: a week of anonymous counters, nothing more

struct ImproveArt: View {
    /// nil = not answered yet, true = sharing, false = not sharing.
    var choice: Bool?

    private let heights: [CGFloat] = [0.45, 0.7, 0.55, 0.9, 0.6, 0.35, 0.75]

    var body: some View {
        // Still on purpose: no breathing bars on this step.
        ZStack(alignment: .topTrailing) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 6) {
                        FennyIcon(.chart, size: 15)
                            .foregroundStyle(barColor)
                        RoundedRectangle(cornerRadius: 3).fill(Site.line).frame(width: 74, height: 7)
                    }
                    HStack(alignment: .bottom, spacing: 9) {
                        ForEach(heights.indices, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(barColor.opacity(choice == false ? 0.35 : 0.55 + 0.45 * heights[i]))
                                .frame(width: 18, height: 96 * max(0.15, heights[i]))
                        }
                    }
                    .frame(height: 100, alignment: .bottom)
                    HStack(spacing: 6) {
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 3).fill(Site.line).frame(width: 40, height: 6)
                        }
                    }
                }
                .padding(20)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Site.surface)
                )
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Site.line, lineWidth: 1))
                FennyIcon(choice == false ? .eyeOff : .lock, size: 21)
                    .foregroundStyle(choice == false ? Site.muted : Site.fg)
                    .frame(width: 38, height: 38)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Site.surface2))
                    .offset(x: 14, y: -14)
        }
        .animation(.easeInOut(duration: 0.3), value: choice)
        .accessibilityHidden(true)
        .offset(y: 6)
    }

    private var barColor: Color { choice == false ? Site.subtle : Site.fg2 }
}

// MARK: - 7. Done: what Fenny is, in four plain lines

/// A line icon on a soft round glow, no tile behind it (the site's benefit icons).
struct HaloIcon: View {
    var name: FennyIconName
    var size: CGFloat = 24
    /// Diameter of the glow.
    var halo: CGFloat = 64

    var body: some View {
        // Plain line icon, like the site's benefits: no glow, no tile. `halo` only reserves the slot width.
        FennyIcon(name, size: size)
            .foregroundStyle(Site.fg)
            .frame(width: halo, height: halo)
        .accessibilityHidden(true)
    }
}

/// Four benefits in two calm columns: a plain line icon, a title and one muted line each. No card, no tiles.
struct DoneArt: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotMode) private var snapshotMode
    @State private var shown = false

    private var rows: [(icon: FennyIconName, title: String, detail: String)] {
        [
            (.laptop, String(localized: "Всё на вашем Mac"), String(localized: "Голос и текст никуда не уходят")),
            (.speed, String(localized: "Быстро"), String(localized: "Текст появляется за секунды")),
            (.chip, String(localized: "Локальные открытые модели"), String(localized: "Работает без интернета")),
            (.shield, String(localized: "Безопасно"), String(localized: "Без облака и аккаунтов")),
        ]
    }

    var body: some View {
        let still = reduceMotion || snapshotMode
        Grid(horizontalSpacing: 36, verticalSpacing: 26) {
            ForEach(0..<2, id: \.self) { line in
                GridRow {
                    ForEach(0..<2, id: \.self) { column in
                        let i = line * 2 + column
                        cell(rows[i])
                            // Benefits settle in one after another, once.
                            .opacity(still || shown ? 1 : 0)
                            .offset(y: still || shown ? 0 : 6)
                            .animation(.easeOut(duration: 0.45).delay(0.15 + Double(i) * 0.12), value: shown)
                    }
                }
            }
        }
        .frame(width: 640)
        .offset(y: 12)
        .onAppear { shown = true }
    }

    private func cell(_ row: (icon: FennyIconName, title: String, detail: String)) -> some View {
        HStack(spacing: 6) {
            HaloIcon(name: row.icon, size: 24, halo: 64)
                .padding(.vertical, -8)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(Site.fg)
                Text(row.detail)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Site.muted)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
