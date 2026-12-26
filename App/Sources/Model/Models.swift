import FennyAudio
import Foundation
import FennyCore
import FennyWhisperMLX

// Value types the UI layer renders. `RealBackend` maps module state onto these.

// MARK: - Settings

enum HotkeyChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    case fn, rightOption, rightCommand

    var id: String { rawValue }

    /// Short label for pickers.
    var title: String {
        switch self {
        case .fn: "fn"
        case .rightOption: String(localized: "Правый ⌥")
        case .rightCommand: String(localized: "Правый ⌘")
        }
    }

    /// Key name used inside sentences ("Удерживайте fn и говорите").
    var keyName: String {
        switch self {
        case .fn: "fn"
        case .rightOption: String(localized: "правый ⌥")
        case .rightCommand: String(localized: "правый ⌘")
        }
    }

    /// Glyph for key-cap illustrations.
    var glyph: String {
        switch self {
        case .fn: "fn"
        case .rightOption: "⌥"
        case .rightCommand: "⌘"
        }
    }
}

enum ActivationMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case hold, toggle, both

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hold: String(localized: "Удерживать")
        case .toggle: String(localized: "Переключать")
        case .both: String(localized: "Оба")
        }
    }

    var detail: String {
        switch self {
        case .hold: String(localized: "Говорите, пока держите клавишу. Отпустили — текст вставлен.")
        case .toggle: String(localized: "Нажмите один раз, чтобы начать, и ещё раз, чтобы закончить.")
        case .both: String(localized: "Удерживайте для короткой фразы или нажмите дважды, чтобы говорить без рук.")
        }
    }
}

extension DictationLanguage {
    /// Each language in its own name (how language lists are shown everywhere on macOS).
    var title: String {
        switch self {
        case .auto: String(localized: "Авто")
        case .ru: "Русский"
        case .en: "English"
        case .es: "Español"
        case .de: "Deutsch"
        case .fr: "Français"
        case .pt: "Português"
        }
    }

    var shortTitle: String {
        switch self {
        case .auto: String(localized: "Авто")
        default: rawValue.uppercased()
        }
    }
}

/// App appearance: follow macOS, or force light/dark for Fenny's windows and menu.
/// The recording HUD stays dark in every mode on purpose.
enum AppTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: String(localized: "Системная")
        case .light: String(localized: "Светлая")
        case .dark: String(localized: "Тёмная")
        }
    }
}

/// Settings › «Микрофон». A picked device is kept by `uid` (ids change between reboots); its name is only for
/// showing it while it is not connected. Stays in the settings file — never logged, reported or sent.
enum MicrophoneSetting: Codable, Equatable, Hashable, Sendable {
    /// The Mac's own microphone, whatever else is connected (the default).
    case mac
    /// Whatever macOS uses as the input.
    case system
    case device(uid: String, name: String)

    var preference: MicrophoneChoice.Preference {
        switch self {
        case .mac: .mac
        case .system: .system
        case .device(let uid, _): .device(uid: uid)
        }
    }

    /// For the problem report: the mode only, never which device.
    var reportLabel: String {
        switch self {
        case .mac: "mac"
        case .system: "system"
        case .device: "chosen"
        }
    }

    private enum CodingKeys: String, CodingKey { case mode, uid, name }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decodeIfPresent(String.self, forKey: .mode) {
        case "system": self = .system
        case "device":
            if let uid = try c.decodeIfPresent(String.self, forKey: .uid), !uid.isEmpty {
                self = .device(uid: uid, name: try c.decodeIfPresent(String.self, forKey: .name) ?? "")
            } else {
                self = .mac
            }
        default: self = .mac
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .mac: try c.encode("mac", forKey: .mode)
        case .system: try c.encode("system", forKey: .mode)
        case .device(let uid, let name):
            try c.encode("device", forKey: .mode)
            try c.encode(uid, forKey: .uid)
            try c.encode(name, forKey: .name)
        }
    }
}

/// A connected microphone offered in Settings › «Микрофон».
struct MicrophoneOption: Equatable, Hashable, Sendable {
    var uid: String
    var name: String
}

struct AppSettings: Codable, Equatable, Sendable {
    var hotkey: HotkeyChoice = .fn
    var mode: ActivationMode = .both
    /// «Мои языки»: the languages dictation listens for. One → forced;
    /// several → detected among them. Default: the Mac's preferred languages Fenny supports, plus English.
    var languages: [DictationLanguage] = DictationLanguages.defaultSet() {
        didSet { language = DictationLanguages.legacyValue(for: languages) }
    }
    /// The old single choice (auto/ru/en). Only written next to `languages` so an older build reading the
    /// file still understands it; never read for dictation.
    var language: DictationLanguage = DictationLanguages.legacyValue(for: DictationLanguages.defaultSet())
    /// Rule cleanup (fillers, repeats, self-corrections, capitalization). v1 has no LLM pass.
    var cleanupEnabled: Bool = true
    var restoreClipboard: Bool = true
    var soundsEnabled: Bool = true
    /// How long dictations stay in the history; `.off` keeps none.
    var historyRetention: HistoryRetention = .default
    /// On by default; the login item is registered once onboarding is finished.
    var launchAtLogin: Bool = true
    var theme: AppTheme = .system
    /// Release the speech model from memory after a while without dictation; the next press
    /// reloads it while the user is still speaking. Off by default: instant dictation matters more.
    /// No UI since the 8-bit model (~0.9 GB): the model simply stays loaded. Kept for the debug
    /// memory measurement and old settings files.
    var unloadModelWhenIdle: Bool = false
    /// «Помогать улучшать Fenny»: daily usage statistics + automatic crash reports.
    /// False until setup asks; «Да» is preselected there (docs/telemetry.md).
    var shareUsageStatistics: Bool = false
    /// Global ⌃⌥V: «Вставить последнюю диктовку» (also brings back a just-cancelled recording).
    var pasteLastShortcutEnabled: Bool = true
    /// Настройки › Словарь «Предлагать исправленные слова»: after a dictation, offer to add a word the user
    /// fixed by hand to the dictionary. On by default.
    var suggestCorrections: Bool = true
    /// Settings › «Микрофон»: the Mac's own microphone by default, even with Bluetooth
    /// headphones connected; or the system input; or one device picked by hand (`MicrophoneChoice`).
    var microphone: MicrophoneSetting = .mac

    init() {}

    var historyEnabled: Bool { historyRetention != .off }

    /// "Удерживайте fn и говорите" — adapts to hotkey and mode.
    var hotkeyHint: String {
        switch mode {
        case .hold, .both: String(localized: "Удерживайте \(hotkey.keyName) и говорите")
        case .toggle: String(localized: "Нажмите \(hotkey.keyName), чтобы начать говорить")
        }
    }

    /// Menu header while recording: how to finish and paste. Hold → release the key; hands-free
    /// (double tap, or toggle mode) → press it again (the HUD's ✓ does the same).
    func finishHint(locked: Bool) -> String {
        locked ? String(localized: "Нажмите \(hotkey.keyName), чтобы вставить")
               : String(localized: "Отпустите \(hotkey.keyName), чтобы вставить")
    }

    /// Onboarding «Попробуйте»: the whole gesture in one line — when the text shows up is the part
    /// people miss («удерживайте и говорите» alone left them waiting with the key still down).
    /// `.both` reads as hold-to-talk: the double tap is a later discovery, not a first lesson.
    var practiceHint: String {
        switch mode {
        case .hold, .both: String(localized: "Удерживайте \(hotkey.keyName) и говорите. Отпустите — текст появится в поле ниже.")
        case .toggle: String(localized: "Нажмите \(hotkey.keyName) и говорите. Нажмите ещё раз — текст появится в поле ниже.")
        }
    }

    /// Mode as the pure routing layer in FennyCore names it.
    var dictationMode: DictationMode {
        switch mode {
        case .hold: .holdToTalk
        case .toggle: .toggle
        case .both: .both
        }
    }

    // Tolerant decoding: missing keys keep their defaults, so adding a setting never resets the
    // others. `cleanupEnabled` keeps its pre-v1 storage key.
    enum CodingKeys: String, CodingKey {
        case hotkey, mode, language, languages, restoreClipboard, soundsEnabled, historyRetention, launchAtLogin, theme
        case unloadModelWhenIdle, shareUsageStatistics, pasteLastShortcutEnabled, suggestCorrections, microphone
        case cleanupEnabled = "llmCleanupEnabled"
    }

    /// True when a stored settings file already has «Мои языки» (otherwise it was migrated on load).
    static func hasLanguages(_ data: Data) -> Bool {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?[CodingKeys.languages.rawValue] != nil
    }

    /// Keys from older versions, read only for migration.
    private enum LegacyKeys: String, CodingKey { case historyEnabled }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        hotkey = try c.decodeIfPresent(HotkeyChoice.self, forKey: .hotkey) ?? d.hotkey
        mode = try c.decodeIfPresent(ActivationMode.self, forKey: .mode) ?? d.mode
        // «Мои языки», or migrated from the old single choice (Auto → the default set, a language → just it).
        // Codes as strings: one unknown code (a newer build's language) must not reset the whole set.
        languages = DictationLanguages.fromStored(
            codes: (try? c.decodeIfPresent([String].self, forKey: .languages)) ?? nil,
            legacy: (try? c.decodeIfPresent(String.self, forKey: .language)) ?? nil)
        language = DictationLanguages.legacyValue(for: languages)
        cleanupEnabled = try c.decodeIfPresent(Bool.self, forKey: .cleanupEnabled) ?? d.cleanupEnabled
        restoreClipboard = try c.decodeIfPresent(Bool.self, forKey: .restoreClipboard) ?? d.restoreClipboard
        soundsEnabled = try c.decodeIfPresent(Bool.self, forKey: .soundsEnabled) ?? d.soundsEnabled
        if let retention = try? c.decodeIfPresent(HistoryRetention.self, forKey: .historyRetention) {
            historyRetention = retention
        } else if let legacy = try? decoder.container(keyedBy: LegacyKeys.self),
                  let enabled = try? legacy.decodeIfPresent(Bool.self, forKey: .historyEnabled) {
            // Before retention there was an on/off switch: on → the default window, off → none.
            historyRetention = enabled ? .default : .off
        } else {
            historyRetention = d.historyRetention
        }
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        theme = try c.decodeIfPresent(AppTheme.self, forKey: .theme) ?? d.theme
        unloadModelWhenIdle = d.unloadModelWhenIdle  // the switch is gone; ignore a stored value
        shareUsageStatistics = try c.decodeIfPresent(Bool.self, forKey: .shareUsageStatistics) ?? d.shareUsageStatistics
        pasteLastShortcutEnabled = try c.decodeIfPresent(Bool.self, forKey: .pasteLastShortcutEnabled) ?? d.pasteLastShortcutEnabled
        suggestCorrections = try c.decodeIfPresent(Bool.self, forKey: .suggestCorrections) ?? d.suggestCorrections
        microphone = (try? c.decodeIfPresent(MicrophoneSetting.self, forKey: .microphone)) ?? d.microphone
    }
}

extension HistoryRetention: @retroactive Identifiable {
    public var id: String { rawValue }

    var title: String {
        switch self {
        case .off: String(localized: "Не хранить")
        case .oneDay: String(localized: "1 день")
        case .twoDays: String(localized: "2 дня")
        case .sevenDays: String(localized: "7 дней")
        case .thirtyDays: String(localized: "30 дней")
        }
    }
}

// MARK: - Models

/// Whether the active speech model can take a dictation right now. Separate from `ModelStatus`
/// (which is per row and about disk): loading a model into memory takes seconds — or, the first
/// time a model is used on this Mac, minutes, while CoreML specializes it for the chip.
enum ASRReadiness: Equatable, Sendable {
    case notInstalled
    case downloading
    case preparing(firstTime: Bool)
    case ready
    case failed(String)

    var isReady: Bool { self == .ready }

    /// For the log: the state without its (possibly path-carrying) message.
    var logLabel: String {
        switch self {
        case .notInstalled: "notInstalled"
        case .downloading: "downloading"
        case .preparing: "preparing"
        case .ready: "ready"
        case .failed: "failed"
        }
    }

    var isPreparing: Bool {
        if case .preparing = self { return true }
        return false
    }

    /// One-line status for the menu bar / settings row.
    var title: String {
        switch self {
        case .notInstalled: String(localized: "Нет модели распознавания")
        case .downloading: String(localized: "Скачиваю модель…")
        case .preparing: String(localized: "Готовлю модель…")
        case .ready: String(localized: "Готов")
        case .failed: String(localized: "Модель не загрузилась")
        }
    }

    /// Longer explanation under the title, when there is something to explain.
    var detail: String? {
        switch self {
        case .notInstalled: String(localized: "Скачайте модель в настройках — без неё диктовка не работает.")
        case .downloading: nil
        case .preparing(let firstTime):
            firstTime
                ? String(localized: "При первом запуске это может занять несколько минут — один раз. Дальше будет секунды.")
                : String(localized: "Обычно несколько секунд.")
        case .ready: nil
        case .failed(let message): message
        }
    }

    /// Short message for the HUD when the hotkey is pressed too early.
    var blockingMessage: String? {
        switch self {
        case .notInstalled: String(localized: "Сначала скачайте модель в настройках")
        case .downloading: String(localized: "Модель ещё скачивается…")
        case .preparing(let firstTime): firstTime ? String(localized: "Модель ещё готовится (первый раз — несколько минут)…") : String(localized: "Модель ещё готовится…")
        case .failed: String(localized: "Модель не загрузилась — см. настройки")
        case .ready: nil
        }
    }
}

enum ModelStatus: Equatable, Sendable {
    case notInstalled
    case downloading(progress: Double)
    case installed

    var isInstalled: Bool { self == .installed }

    var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }
}

struct ModelRow: Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var sizeBytes: Int64
    var status: ModelStatus
    var recommended: Bool = false
    /// Why the last download failed (cleared when a new one starts). Shown with «Повторить»
    /// and «Сообщить о проблеме».
    var downloadFailure: ModelDownloadFailure? = nil

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

// MARK: - Permissions

enum PermissionKind: String, CaseIterable, Identifiable, Sendable {
    case microphone, accessibility, inputMonitoring

    var id: String { rawValue }

    /// What the user is asked for. Input Monitoring is not: Fenny's listen-only key tap is allowed by
    /// Accessibility too, which inserting text needs anyway — and once Accessibility is on, macOS reports
    /// Input Monitoring as granted without listing Fenny there, which only confused people. It stays
    /// tracked for the tap logic and problem reports.
    static let userFacing: [PermissionKind] = [.microphone, .accessibility]

    var title: String {
        switch self {
        case .microphone: String(localized: "Микрофон")
        case .accessibility: String(localized: "Универсальный доступ")
        case .inputMonitoring: String(localized: "Мониторинг ввода")
        }
    }

    var detail: String {
        switch self {
        case .microphone: String(localized: "Чтобы слышать вас, пока нажата клавиша диктовки.")
        case .accessibility: String(localized: "Чтобы вставлять текст в активное приложение.")
        case .inputMonitoring: String(localized: "Чтобы замечать нажатие клавиши диктовки в любом приложении.")
        }
    }

    var icon: FennyIconName {
        switch self {
        case .microphone: .mic
        case .accessibility: .accessibility
        case .inputMonitoring: .keyboard
        }
    }
}

enum PermissionStatus: Equatable, Sendable {
    case granted, denied, unknown

    var title: String {
        switch self {
        case .granted: String(localized: "Разрешено")
        case .denied: String(localized: "Не выдано")
        case .unknown: String(localized: "Проверяем…")
        }
    }
}

struct PermissionsState: Equatable, Sendable {
    var microphone: PermissionStatus = .unknown
    var accessibility: PermissionStatus = .unknown
    var inputMonitoring: PermissionStatus = .unknown

    subscript(kind: PermissionKind) -> PermissionStatus {
        get {
            switch kind {
            case .microphone: microphone
            case .accessibility: accessibility
            case .inputMonitoring: inputMonitoring
            }
        }
        set {
            switch kind {
            case .microphone: microphone = newValue
            case .accessibility: accessibility = newValue
            case .inputMonitoring: inputMonitoring = newValue
            }
        }
    }

    var allGranted: Bool {
        PermissionKind.userFacing.allSatisfy { self[$0] == .granted }
    }
}

// MARK: - History

struct HistoryRow: Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var date: Date
    var text: String
    /// Raw recognizer output before cleanup, if kept.
    var rawText: String?
    /// Human-readable name of the app that received the text.
    var appName: String?
    var duration: TimeInterval
}

// MARK: - Vocabulary

struct VocabularyRow: Identifiable, Equatable, Codable, Sendable {
    var id: UUID = UUID()
    /// Canonical spelling that ends up in the text ("Kubernetes").
    var canonical: String
    /// How the user tends to pronounce it ("кубернетис", "кубер").
    var spokenForms: [String]
}
