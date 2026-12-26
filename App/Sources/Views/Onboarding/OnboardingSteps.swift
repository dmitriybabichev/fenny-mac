import AppKit
import FennyCore
import FennyWhisperMLX
import SwiftUI

// MARK: - 1. Welcome

struct WelcomeStep: View {
    var model: AppViewModel

    var body: some View {
        StepLayout(
            title: String(localized: "Добро пожаловать в Fenny"),
            subtitle: String(localized: "Удерживайте \(model.settings.hotkey.keyName), говорите, отпустите — текст появится там, где курсор.")
        ) {
            WelcomeArt()
        } content: {
            HStack(spacing: 10) {
                chip(.lock, "Работает офлайн")
                chip(.lang, "Несколько языков")
                chip(.sparkle, "Без «эээ» и повторов")
            }
        }
    }

    private func chip(_ icon: FennyIconName, _ title: LocalizedStringKey) -> some View {
        HStack(spacing: 6) {
            FennyIcon(icon, size: 14)
                .foregroundStyle(Site.fg2)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Site.fg)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Capsule().fill(Site.surface))
        .overlay(Capsule().strokeBorder(Site.line, lineWidth: 1))
    }
}

// MARK: - 2. Permissions

struct PermissionsStep: View {
    var model: AppViewModel
    var onDone: () -> Void
    @Environment(\.snapshotMode) private var snapshotMode

    private var current: PermissionKind? { model.nextMissingPermission }

    var body: some View {
        StepLayout(
            title: String(localized: "Два разрешения"),
            subtitle: String(localized: "Нажмите «Разрешить» — Fenny по очереди откроет нужные настройки.")
        ) {
            PermissionsArt(permissions: model.permissions, current: current)
        } content: {
            action
        }
        .onAppear { model.refreshPermissions() }
        .onDisappear { model.stopGuidedPermissions() }
        .onChange(of: readyToContinue) { _, ready in
            guard ready else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(900))
                if readyToContinue { onDone() }
            }
        }
        .onChange(of: model.hotkeyNeedsRestart) { _, needs in
            // macOS applies Input Monitoring only to a fresh process: restart and come back here.
            if needs, model.permissions.allGranted, !snapshotMode {
                model.relaunch(resumingOnboardingAt: OnboardingStep.fnKey.rawValue)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.permissions)
        .animation(.easeInOut(duration: 0.25), value: model.guidedPermissionFlow)
    }

    private var readyToContinue: Bool { model.permissions.allGranted && model.hotkeyActive }

    @ViewBuilder
    private var action: some View {
        if model.permissions.allGranted {
            if model.hotkeyNeedsRestart || !model.hotkeyActive {
                StepNote(lead: .thinking(Site.accent),
                         text: String(localized: "Перезапускаю Fenny, чтобы macOS применила разрешения…"))
            } else {
                StepNote(lead: .icon(.checkCircle, Site.fg),
                         text: String(localized: "Всё готово"), emphasized: true)
            }
        } else if model.guidedPermissionFlow, let current {
            VStack(spacing: 14) {
                if current == .microphone && model.permissions.microphone != .denied {
                    StepNote(lead: .thinking(Site.accent),
                             text: String(localized: "Нажмите «Разрешить» в системном окне."))
                } else {
                    StepNote(lead: .thinking(Site.accent),
                             text: String(localized: "В окне macOS нажмите «Открыть Системные настройки» и включите переключатель у Fenny — дальше я сам."))
                    Button("Открыть настройки") { model.openPermissionSettings(current) }
                        .buttonStyle(SiteSecondaryButtonStyle())
                }
            }
        } else {
            VStack(spacing: 12) {
                Button("Разрешить") { model.startGuidedPermissions() }
                    .buttonStyle(SitePrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                if let current {
                    Text(current.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Site.subtle)
                }
            }
        }
    }
}

// MARK: - 3. fn key

/// Which key starts dictation. fn is the natural one but macOS usually has it busy (emoji, input
/// source, its own dictation) — freeing it is a System Settings trip some people don't want, so the
/// right ⌥ / ⌘ are offered right here and need nothing from macOS.
struct FnKeyStep: View {
    var model: AppViewModel
    var onDone: () -> Void
    @Environment(\.snapshotMode) private var snapshotMode
    /// fn went from busy to free while this step was on screen: confirm it in place of the how-to.
    @State private var freedHere = false

    private var hotkey: HotkeyChoice { model.settings.hotkey }
    private var fnBusy: Bool { hotkey == .fn && model.fnKeyIsFree != true }

    var body: some View {
        // No illustration: the choice itself is the whole step; the macOS how-to shows up only when
        // fn is chosen and macOS still has it busy.
        StepLayout(
            title: String(localized: "Клавиша для диктовки"),
            subtitle: String(localized: "Удобнее всего fn. Если не хотите её освобождать — возьмите другую."),
            artHeight: 118
        ) {
            Color.clear
        } content: {
            VStack(spacing: 14) {
                HStack(spacing: 10) {
                    ForEach(HotkeyChoice.allCases) { option($0) }
                }
                if fnBusy {
                    instructions.transition(.opacity)
                } else if hotkey == .fn, freedHere {
                    freedCard.transition(.opacity)
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.fnKeyIsFree)
        .animation(.easeInOut(duration: 0.25), value: hotkey)
        .task {
            guard !snapshotMode else { return }
            // System Settings has no change notification for this; poll while the step is visible.
            var wasFree = model.fnKeyIsFree
            while !Task.isCancelled {
                model.refreshFnKeyState()
                if hotkey == .fn, wasFree == false, model.fnKeyIsFree == true {
                    freedHere = true
                    model.bringOnboardingToFront?()
                    // Let the confirmation register, then move on by itself.
                    try? await Task.sleep(for: .seconds(1.2))
                    if !Task.isCancelled, hotkey == .fn, model.fnKeyIsFree == true { onDone() }
                }
                wasFree = model.fnKeyIsFree
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// SF Symbols' globe: a text glyph, so it takes the line's font and sits centred on the letters
    /// (the drawn inline icon rode on the baseline, higher than the text).
    private var globe: Text { Text(Image(systemName: "globe")) }

    private func option(_ choice: HotkeyChoice) -> some View {
        let selected = hotkey == choice
        return Button {
            model.settings.hotkey = choice
        } label: {
            VStack(spacing: 3) {
                (choice == .fn ? Text(verbatim: "fn ") + globe : Text(choice.title))
                    .font(.fennyBodyMedium)
                    .foregroundStyle(Site.fg)
                Text(choice == .fn ? String(localized: "Рекомендуем") : String(localized: "Без настройки macOS"))
                    .font(.fennyCaption)
                    .foregroundStyle(Site.muted)
            }
            .frame(width: 185)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? Site.surface2 : Site.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? Site.fg : Site.line, lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Plain text, macOS' own words (System Settings' strings, macOS 14–26) so they can be matched on screen.
    private var instructions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                stepNumber(1)
                Text("Откройте Системные настройки → Клавиатура")
                Spacer(minLength: 8)
                Button("Открыть") { model.openKeyboardSettings() }
                    .buttonStyle(SiteSecondaryButtonStyle())
            }
            HStack(spacing: 10) {
                stepNumber(2)
                Text("Нажатие клавиши \(globe)") + Text(verbatim: " → ") + Text("действие не требуется")
                Spacer(minLength: 0)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Site.fg)
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 576, height: instructionsHeight)
        .siteCard(radius: 12)
    }

    /// Same frame as the how-to it replaces, so nothing jumps before the step moves on.
    private var freedCard: some View {
        HStack(spacing: 10) {
            FennyIcon(.checkCircle, size: 20)
                .foregroundStyle(Color.fennySuccess)
            Text("fn свободна — всё готово")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Site.fg)
        }
        .frame(width: 576, height: instructionsHeight)
        .siteCard(radius: 12)
    }

    private let instructionsHeight: CGFloat = 82

    private func stepNumber(_ n: Int) -> some View {
        Text(verbatim: "\(n)")
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(Site.fg)
            .frame(width: 20, height: 20)
            .background(Circle().fill(Site.surface2))
    }
}

// MARK: - 4. Models

struct ModelsStep: View {
    var model: AppViewModel
    @Environment(\.snapshotMode) private var snapshotMode

    private var recommended: [ModelRow] { model.models.filter(\.recommended) }
    private var anyDownloading: Bool { recommended.contains { $0.status.isDownloading } }
    private var failure: ModelDownloadFailure? { recommended.lazy.compactMap(\.downloadFailure).first }
    private var allInstalled: Bool { model.recommendedModelsInstalled }

    private var subtitle: String {
        let size = ByteCountFormatter.string(
            fromByteCount: recommended.reduce(0) { $0 + $1.sizeBytes }, countStyle: .file)
        return String(localized: "Около \(size), скачивается один раз. Дальше всё работает без интернета.")
    }

    /// Combined progress of the recommended downloads, weighted by size.
    private var phase: ModelsArt.Phase {
        if allInstalled {
            switch model.asrReadiness {
            case .preparing: return .preparing
            case .failed: return .failed
            default: return .ready
            }
        }
        guard anyDownloading else { return failure == nil ? .waiting : .failed }
        let total = max(1, recommended.reduce(0) { $0 + $1.sizeBytes })
        let done = recommended.reduce(0.0) { sum, row in
            switch row.status {
            case .downloading(let progress): sum + progress * Double(row.sizeBytes)
            case .installed: sum + Double(row.sizeBytes)
            case .notInstalled: sum
            }
        }
        return .downloading(done / Double(total))
    }

    var body: some View {
        StepLayout(title: allInstalled ? String(localized: "Модель готова")
                          : anyDownloading ? String(localized: "Скачиваем модель") : String(localized: "Скачать модель"),
                   subtitle: subtitle) {
            ModelsArt(phase: phase)
        } content: {
            if allInstalled {
                readinessLabel
            } else if let failure, !anyDownloading {
                VStack(spacing: 14) {
                    StepNote(lead: .icon(.alertCircle, Site.danger),
                             text: UserFacingText.message(for: failure))
                    ProblemActions(retryTitle: String(localized: "Повторить"),
                                   retry: { model.downloadRecommendedModels() },
                                   report: { model.reportProblem(from: .downloadError) },
                                   compact: false)
                }
            } else if !anyDownloading {
                Button("Скачать модель") { model.downloadRecommendedModels() }
                    .buttonStyle(SitePrimaryButtonStyle())
            } else {
                Text("Можно не ждать — загрузка продолжится в фоне.")
                    .font(.system(size: 12))
                    .foregroundStyle(Site.subtle)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.models)
        .animation(.easeInOut(duration: 0.25), value: model.asrReadiness)
        .onAppear {
            guard !snapshotMode else { return }
            if !allInstalled && !anyDownloading && failure == nil { model.downloadRecommendedModels() }
        }
    }

    /// Downloaded is not yet usable: the first load specializes the model for this chip and can take
    /// minutes. Say so, and make clear the user may move on meanwhile.
    @ViewBuilder
    private var readinessLabel: some View {
        switch model.asrReadiness {
        case .ready:
            StepNote(lead: .icon(.checkCircle, Site.fg),
                     text: String(localized: "Модель готова"), emphasized: true)
        case .preparing(let firstTime):
            StepNote(lead: .thinking(Site.busy),
                     text: firstTime
                        ? String(localized: "При первом запуске это может занять несколько минут — один раз. Можно нажать «Далее»: Fenny сообщит, когда будет готов.")
                        : String(localized: "Несколько секунд. Можно продолжать."))
        case .failed(let message):
            VStack(spacing: 14) {
                StepNote(lead: .icon(.alertCircle, Site.danger), text: message)
                ProblemActions(retryTitle: String(localized: "Попробовать снова"),
                               retry: { model.retryModelPreparation() },
                               report: { model.reportProblem(from: .modelError) },
                               compact: false)
            }
        case .downloading, .notInstalled:
            EmptyView()
        }
    }
}

// MARK: - 5. Practice

struct PracticeStep: View {
    var model: AppViewModel
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.snapshotMode) private var snapshotMode

    var body: some View {
        StepLayout(
            title: String(localized: "Попробуйте"),
            subtitle: model.settings.practiceHint
        ) {
            PracticeArt(model: model)
        } content: {
            VStack(spacing: 10) {
                field
                HStack(spacing: 8) {
                    StatusDot(color: model.isRecording ? Site.recording : Site.success, pulsing: model.isRecording)
                    Text(model.statusText)
                        .font(.fennyCaption)
                        .foregroundStyle(Site.muted)
                        .contentTransition(.opacity)
                }
                .animation(.easeInOut(duration: 0.2), value: model.dictationState)
            }
        }
        .onAppear { if !snapshotMode { focused = true } }
    }

    private var field: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text("Например: «Привет, это Fenny. Сделай рефакторинг useEffect и закоммить в main».")
                    .font(.fennyBody)
                    .foregroundStyle(Site.subtle)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .allowsHitTesting(false)
            }
            if !snapshotMode {
                TextEditor(text: $text)
                    .font(.fennyBody)
                    .foregroundStyle(Site.fg)
                    .multilineTextAlignment(.leading)
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 8)
            }
        }
        .frame(maxWidth: 560, alignment: .topLeading)
        .frame(height: 84, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Site.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(model.isRecording ? Site.fg2 : Site.line,
                              lineWidth: model.isRecording ? 1.5 : 1)
        )
        .animation(.easeOut(duration: 0.2), value: model.isRecording)
    }
}

// MARK: - 6. Help improve (asked once; «Да, помогать» preselected)

struct ImproveStep: View {
    /// «Помогать улучшать 🦊 Fenny?»: the orange fennec mark (as in the Settings sidebar header) right before «Fenny»,
    /// as tall as the title's capitals and sitting on its baseline; a no-break space keeps it with the word.
    static var title: Text {
        let full = String(localized: "Помогать улучшать Fenny?")
        guard let range = full.range(of: "Fenny"), let mark = fennecMark(height: titleCapHeight) else { return Text(full) }
        let markText = Text(Image(nsImage: mark).renderingMode(.template))
            .foregroundStyle(Color.fennyFennec)
        return Text(full[..<range.lowerBound]) + markText + Text("\u{00A0}" + full[range.lowerBound...])
    }

    /// Cap height of `Site.title(30)` (system serif, medium).
    private static var titleCapHeight: CGFloat {
        let base = NSFont.systemFont(ofSize: 30, weight: .medium)
        let serif = base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 30) }
        return (serif ?? base).capHeight
    }

    /// The template mark scaled to `height` points (its 1x/2x/3x bitmaps stay; only the drawing size changes).
    private static func fennecMark(height: CGFloat) -> NSImage? {
        guard let source = NSImage(named: "FennecMark"), source.size.height > 0,
              let mark = source.copy() as? NSImage else { return nil }
        mark.size = NSSize(width: source.size.width / source.size.height * height, height: height)
        mark.isTemplate = true
        return mark
    }

    /// What a first run shows selected before the user answers (nil = nothing preselected). A preselection is
    /// stored as soon as the step appears, so pressing «Далее» keeps it. Earlier answers always win.
    static let initialChoice: Bool? = true

    var model: AppViewModel
    @State private var choice: Bool?
    @Environment(\.snapshotMode) private var snapshotMode

    init(model: AppViewModel) {
        self.model = model
        // Replaying onboarding shows the answer given before.
        _choice = State(initialValue: model.usageStatisticsChoiceMade ? model.settings.shareUsageStatistics : Self.initialChoice)
    }

    var body: some View {
        StepLayout(
            title: Self.title,
            subtitle: String(localized: "Обезличенные счётчики: сколько было диктовок и ошибок, как быстро работает распознавание. И отчёты о сбоях."),
            artHeight: 226
        ) {
            ImproveArt(choice: choice)
        } content: {
            VStack(spacing: 14) {
                privacyCard
                HStack(spacing: 12) {
                    option(true, icon: .chart, title: String(localized: "Да, помогать"),
                           detail: String(localized: "Только счётчики"))
                    option(false, icon: .eyeOff, title: String(localized: "Нет, спасибо"),
                           detail: String(localized: "Ничего не отправлять"))
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: choice)
        .onAppear {
            guard !snapshotMode, !model.usageStatisticsChoiceMade, let initial = Self.initialChoice else { return }
            model.chooseUsageStatistics(initial)
        }
    }

    /// The one promise that holds whatever the answer is.
    private var privacyCard: some View {
        HStack(spacing: 12) {
            FennyIcon(.lock, size: 20)
                .foregroundStyle(Color.fennySuccess)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.fennySuccess.opacity(0.14)))
            Text("Ваш голос и текст никогда не покидают Mac — ни в каком виде, даже зашифрованными. Статистика — только счётчики и отчёты о сбоях.")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Site.fg)
                .lineSpacing(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: 484)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Site.surface))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.fennySuccess.opacity(0.45), lineWidth: 1))
    }

    private func option(_ value: Bool, icon: FennyIconName, title: String, detail: String) -> some View {
        let selected = choice == value
        return Button {
            choice = value
            model.chooseUsageStatistics(value)
        } label: {
            HStack(spacing: 10) {
                FennyIcon(selected ? .checkCircle : .circle, size: 20)
                    .foregroundStyle(selected ? Site.fg : Site.subtle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.fennyBodyMedium)
                        .foregroundStyle(Site.fg)
                    Text(detail)
                        .font(.fennyCaption)
                        .foregroundStyle(Site.muted)
                }
                Spacer(minLength: 0)
                FennyIcon(icon, size: 17)
                    .foregroundStyle(selected ? Site.fg : Site.subtle)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(width: 236)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? Site.surface2 : Site.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? Site.fg : Site.line, lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .multilineTextAlignment(.leading)
    }
}

// MARK: - 7. Done

struct DoneStep: View {
    var body: some View {
        StepLayout(title: String(localized: "onboarding.done.title", defaultValue: "Всё готово"), subtitle: nil as String?) {
            DoneArt()
        } content: {
            EmptyView()
        }
    }
}
