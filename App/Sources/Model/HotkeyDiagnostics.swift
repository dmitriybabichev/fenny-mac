import Foundation
import FennyCore
import FennySystem

/// What the Settings indicator next to the key picker shows: does macOS see the key, does it reach
/// Fenny, does Fenny take it as a press (and if not, why). Refreshed a few times a second while shown.
enum HotkeyKeyCheck: Equatable {
    /// macOS does not report the key as down (not pressed, or macOS never sees it).
    case notPressed
    /// macOS sees it, Fenny's key capture got nothing.
    case notDelivered
    /// Same, while secure input is on.
    case secureInput
    /// Fenny got the press, but under another key code.
    case otherKeyCode
    /// Fenny got the key with these modifiers (display names) also reported as held.
    case otherModifiers(String)
    case notAccepted
    case accepted

    init(_ status: TriggerWatch.LiveStatus) {
        switch status {
        case .notPressed: self = .notPressed
        case .notDelivered: self = .notDelivered
        case .notDeliveredSecureInput: self = .secureInput
        case .otherKeyCode: self = .otherKeyCode
        case .otherModifiers(let mods): self = .otherModifiers(Self.displayNames(mods))
        case .notAccepted: self = .notAccepted
        case .accepted: self = .accepted
        }
    }

    var isGood: Bool { self == .accepted }
    var isProblem: Bool { self != .accepted && self != .notPressed }

    var text: String {
        switch self {
        case .notPressed: String(localized: "Нажмите клавишу. Если здесь ничего не меняется, macOS её не видит.")
        case .notDelivered: String(localized: "macOS видит нажатие, но до Fenny оно не доходит")
        case .secureInput: String(localized: "macOS видит нажатие, но сейчас включён защищённый ввод")
        case .otherKeyCode: String(localized: "Fenny получает нажатие, но как другую клавишу")
        case .otherModifiers(let names): String(localized: "Fenny видит клавишу, но macOS сообщает, что зажата \(names)")
        case .notAccepted: String(localized: "Fenny видит клавишу, но не принимает нажатие")
        case .accepted: String(localized: "Fenny видит нажатие")
        }
    }

    /// macOS' own key names (the same in every language).
    static func displayNames(_ mods: KeyModifiers) -> String {
        var parts: [String] = []
        if mods.contains(.shift) { parts.append("Shift") }
        if mods.contains(.control) { parts.append("Control") }
        if mods.contains(.option) { parts.append("Option") }
        if mods.contains(.command) { parts.append("Command") }
        if mods.contains(.fn) { parts.append("fn") }
        return parts.joined(separator: ", ")
    }
}

/// The dictation-key part of «Сообщить о проблеме», taken when the report is sent, saved or copied.
struct HotkeyReport {
    /// Value of «Клавиша диктовки работает».
    var verdict: String
    var section: DiagnosticsReport.Section

    @MainActor
    static func make(_ monitor: HotkeyMonitor) -> HotkeyReport {
        let snapshot = monitor.snapshot()
        let verdict: String = switch snapshot.verdict {
        case .ok: String(localized: "да")
        case .noTap: String(localized: "нет")
        case .tapOff: String(localized: "нет: перехват выключен")
        case .secureInput: String(localized: "нет: включён защищённый ввод")
        case .deaf: String(localized: "нет: перехват не получает нажатия")
        case .missedPresses: String(localized: "нет: нажатия не распознаны")
        case .untested: String(localized: "не проверено: нажатий ещё не было")
        }
        return HotkeyReport(verdict: verdict,
                            section: .init(title: String(localized: "Клавиша диктовки: подробно"),
                                           items: snapshot.reportItems()))
    }
}
