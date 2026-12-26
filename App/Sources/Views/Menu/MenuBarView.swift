import SwiftUI
import FennyCore
import FennySystem

/// Menu bar icon: the fennec mark (template image), with a small badge for the busy states.
struct MenuBarLabel: View {
    var model: AppViewModel

    var body: some View {
        Image(nsImage: MenuBarIcon.image(for: badge))
            .accessibilityLabel("Fenny: \(model.statusText)")
    }

    private var badge: MenuBarIcon.Badge {
        switch model.dictationState {
        case .recording: .recording
        case .transcribing, .cleaning, .inserting: .working
        // The learned-word notice («Fenny добавлено в словарь») rides on `.error` but is good news.
        case .error: if case .undoLearnedWord? = model.hudNoticeAction { .none } else { .error }
        case .idle, .cancelled: .none
        }
    }
}

/// Builds the status item image: `FennecMark` drawn at 15 pt tall (≈ 20 pt wide — the size of
/// typical menu bar icons), with a small SF Symbol badge disc for the busy states punched INTO the
/// bottom-right corner, so the icon never changes width and the neighbours don't shift. Template, so
/// macOS tints it for light/dark menu bars and the highlighted state.
@MainActor
enum MenuBarIcon {
    enum Badge: CaseIterable { case none, recording, working, error }

    static let height: CGFloat = 15

    private static var cache: [Badge: NSImage] = [:]

    static func image(for badge: Badge) -> NSImage {
        if let cached = cache[badge] { return cached }
        let image = make(badge)
        cache[badge] = image
        return image
    }

    private static func make(_ badge: Badge) -> NSImage {
        guard let mark = NSImage(named: "FennecMark") else {
            return NSImage(systemSymbolName: "waveform", accessibilityDescription: "Fenny") ?? NSImage()
        }
        let size = NSSize(width: (mark.size.width / mark.size.height * height).rounded(), height: height)
        let symbolName: String? = switch badge {
        case .none: nil
        case .recording: "mic.fill"
        case .working: "ellipsis"
        case .error: "exclamationmark"
        }
        let symbol = symbolName.flatMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 6, weight: .bold))
        }
        let image = NSImage(size: size, flipped: false) { _ in
            mark.draw(in: NSRect(origin: .zero, size: size))
            guard let symbol else { return true }
            let disc = NSRect(x: size.width - 9.5, y: 0, width: 9.5, height: 9.5)
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            NSBezierPath(ovalIn: disc.insetBy(dx: -1.25, dy: -1.25)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setFill()
            NSBezierPath(ovalIn: disc).fill()
            // The symbol is punched out of the disc.
            let s = symbol.size
            let symbolRect = NSRect(x: disc.midX - s.width / 2, y: disc.midY - s.height / 2, width: s.width, height: s.height)
            symbol.draw(in: symbolRect, from: .zero, operation: .destinationOut, fraction: 1)
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// The popover under the menu bar icon.
struct MenuBarView: View {
    var model: AppViewModel
    var windows: WindowsController
    @State private var copied = false

    private var updater: AppUpdater { windows.updater }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 12)

            Divider().overlay(Color.fennySeparator)

            if model.hasInstalledASRModel || model.isDownloadingAnyModel {
                lastDictation
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            } else {
                downloadCallToAction
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }

            Divider().overlay(Color.fennySeparator)

            footer
                .padding(8)
        }
        .frame(width: 300)
        .background(Color.fennyBackground)
    }

    // MARK: Pieces

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            StatusDot(color: statusColor, pulsing: model.isRecording)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.statusText)
                    .font(.fennyHeadline)
                    .foregroundStyle(Color.fennyText)
                    .contentTransition(.opacity)
                Text(model.statusDetail)
                    .font(.fennyCaption)
                    .foregroundStyle(Color.fennyTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .animation(.easeInOut(duration: 0.2), value: model.dictationState)
    }

    private var statusColor: Color {
        switch model.dictationState {
        case .idle:
            switch model.asrReadiness {
            case .ready: .fennySuccess
            case .preparing, .downloading: .fennyBusy
            case .notInstalled, .failed: .fennyDanger
            }
        case .recording: .fennyRecording
        case .transcribing, .cleaning, .inserting: .fennyBusy
        case .error: if case .undoLearnedWord? = model.hudNoticeAction { .fennySuccess } else { .fennyDanger }
        case .cancelled: .fennyTextTertiary
        }
    }

    /// Shown instead of the last dictation while no speech model is installed.
    private var downloadCallToAction: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let failure = model.speechModel?.downloadFailure {
                ErrorMessageLine(text: UserFacingText.message(for: failure))
                ProblemActions(retryTitle: String(localized: "Повторить"),
                               retry: { model.downloadRecommendedModels() },
                               report: { model.reportProblem(from: .downloadError) },
                               shortReportTitle: true)
            } else {
                Text("Чтобы начать, нужна модель распознавания. Скачивается один раз (\(model.speechModel?.sizeText ?? "0,9 ГБ")), дальше всё работает без сети.")
                    .font(.fennyCaption)
                    .foregroundStyle(Color.fennyTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    closeMenuBarPanel()
                    model.downloadRecommendedModels()
                    windows.showSettings(tab: .about)
                } label: {
                    HStack(spacing: 6) {
                        FennyIcon(.download, size: 13)
                        Text("Скачать модель")
                    }
                }
                .buttonStyle(AccentButtonStyle(compact: true))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .fill(Color.fennySurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .strokeBorder(Color.fennySeparator, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var lastDictation: some View {
        if let last = model.lastDictation {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Последняя диктовка")
                        .font(.fennySectionLabel)
                        .foregroundStyle(Color.fennyTextTertiary)
                    Spacer()
                    Button {
                        model.copyHistoryItem(last)
                        withAnimation(Theme.quickSpring) { copied = true }
                        Task {
                            try? await Task.sleep(for: .seconds(1.4))
                            withAnimation { copied = false }
                        }
                    } label: {
                        // Same symbols and emphasis as before the redesign; ink instead of the old accent colour.
                        Label(copied ? String(localized: "Скопировано") : String(localized: "Копировать"),
                              systemImage: copied ? "checkmark" : "doc.on.doc")
                            .labelStyle(.titleAndIcon)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(copied ? Color.fennySuccess : Color.fennyText)
                    }
                    .buttonStyle(.plain)
                }
                Text(last.text)
                    .font(.fennyBody)
                    .foregroundStyle(Color.fennyText)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .fill(Color.fennySurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .strokeBorder(Color.fennySeparator, lineWidth: 1)
            )
        } else {
            Text("Пока ничего не надиктовано. \(model.hotkeyHint).")
                .font(.fennyCaption)
                .foregroundStyle(Color.fennyTextTertiary)
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
        }
    }

    private var footer: some View {
        VStack(spacing: 2) {
            // The cancelled recording (if still in memory) or the last result, into the app in front.
            // Short form: the full «Вставить последнюю диктовку» didn't fit the menu width in Russian
            // (Settings › Основные keeps the full title for the ⌃⌥V row).
            MenuRow(title: String(localized: "Вставить последнюю"), icon: .symbol("arrow.uturn.backward"),
                    shortcut: model.settings.pasteLastShortcutEnabled ? GlobalShortcut.Combination.controlOptionV.display : "") {
                model.pasteLastDictation()
            }
            if AppUpdater.hasFeed {
                MenuRow(title: updater.hasPendingUpdate ? String(localized: "Доступно обновление…")
                                                        : String(localized: "Проверить обновления…"),
                        icon: .symbol("arrow.triangle.2.circlepath"),
                        shortcut: "",
                        tint: updater.hasPendingUpdate ? .fennyText : nil) {
                    updater.checkForUpdates()
                }
                .disabled(!updater.canCheckForUpdates)
                .opacity(updater.canCheckForUpdates ? 1 : 0.5)
            }
            MenuRow(title: String(localized: "Сообщить о проблеме…"), icon: .symbol("exclamationmark.bubble"), shortcut: "") {
                model.reportProblem(from: .menu)
            }
            MenuRow(title: String(localized: "Настройки…"), icon: .symbol("gearshape"), shortcut: "⌘,") {
                windows.showSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
            MenuRow(title: String(localized: "Выйти из Fenny"), icon: .symbol("power"), shortcut: "⌘Q") {
                model.quit()
            }
            .keyboardShortcut("q", modifiers: .command)
        }
    }
}

/// Closes the MenuBarExtra popover (SwiftUI's `.window` style keeps it open after a button press).
@MainActor
func closeMenuBarPanel() {
    for window in NSApp.windows where window.isVisible && String(describing: type(of: window)).contains("MenuBarExtra") {
        window.close()
    }
}

/// Hoverable row in the menu footer.
private struct MenuRow: View {
    var title: String
    var icon: AppIcon
    var shortcut: String
    /// Highlights the row (e.g. an update is waiting).
    var tint: Color? = nil
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button {
            // A menu row closes the popover, like a real menu item; then it acts.
            closeMenuBarPanel()
            action()
        } label: {
            HStack(spacing: 10) {
                AppIconView(icon: icon, lineSize: 15, symbolSize: 12)
                    .foregroundStyle(tint ?? Color.fennyTextSecondary)
                    .frame(width: 16)
                Text(title)
                    .font(.fennyBody)
                    .foregroundStyle(tint ?? Color.fennyText)
                Spacer()
                Text(shortcut)
                    .font(.fennyCaption)
                    .foregroundStyle(Color.fennyTextTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                    .fill(Color.fennySurfaceHover.opacity(hovering ? 1 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
