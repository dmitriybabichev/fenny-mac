import Foundation

/// Virtual key codes (ANSI positions, layout-independent) used by the hotkey and inserter code.
public enum KeyCode {
    public static let v: UInt16 = 9
    public static let escape: UInt16 = 53
    public static let leftCommand: UInt16 = 55
    public static let leftOption: UInt16 = 58
    public static let rightCommand: UInt16 = 54
    public static let rightOption: UInt16 = 61
    public static let fn: UInt16 = 63
    /// Synthetic key macOS emits around a lone Globe/Fn tap (emoji picker trigger). Never a user chord.
    public static let globe: UInt16 = 179

    /// Modifier keys: right ⌘ 54, left ⌘ 55, left ⇧ 56, Caps Lock 57, left ⌥ 58, left ⌃ 59, right ⇧ 60,
    /// right ⌥ 61, right ⌃ 62, fn 63.
    static let modifierKeys: ClosedRange<UInt16> = 54...63
    /// Every non-modifier virtual key code (letters, digits, punctuation, Return, Tab, Space, Delete, Esc,
    /// keypad, arrows, Home/End, Page Up/Down, forward delete, Help, F1–F20). macOS keyboard virtual key
    /// codes are all below 128; the Globe key (179) is the trigger itself and not listed.
    static let ordinary: [UInt16] = (0..<128).filter { !modifierKeys.contains($0) }
}

/// Modifier state abstracted away from CGEventFlags so the decision logic stays pure and testable.
public struct KeyModifiers: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let shift = KeyModifiers(rawValue: 1 << 0)
    public static let control = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let command = KeyModifiers(rawValue: 1 << 3)
    public static let fn = KeyModifiers(rawValue: 1 << 4)
}

/// One keyboard event as the decider sees it. `modifiers` is the state *after* the event.
public struct KeyInput: Sendable, Equatable {
    public enum Kind: Sendable { case keyDown, keyUp, flagsChanged }
    public var kind: Kind
    public var keyCode: UInt16
    public var modifiers: KeyModifiers
    public var isRepeat: Bool

    public init(_ kind: Kind, keyCode: UInt16, modifiers: KeyModifiers = [], isRepeat: Bool = false) {
        self.kind = kind
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.isRepeat = isRepeat
    }
}
