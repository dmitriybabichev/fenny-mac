import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Posts synthetic keyboard events to the frontmost app. Abstracted so `TextInserter` is testable.
@MainActor
public protocol KeyEventPosting: AnyObject {
    /// ⌘V.
    func postPasteShortcut() throws
    /// Types text as Unicode key events (fallback for apps that block paste).
    func typeText(_ text: String, chunkDelay: TimeInterval) async throws
}

public enum KeyEventPostingError: Error, LocalizedError, Sendable {
    case eventSourceUnavailable
    case eventCreationFailed
    public var errorDescription: String? {
        switch self {
        case .eventSourceUnavailable: "Не удалось создать источник событий клавиатуры."
        case .eventCreationFailed: "Не удалось создать событие клавиатуры."
        }
    }
}

/// Real implementation on CGEvent. Needs Accessibility (CGPreflightPostEventAccess).
@MainActor
public final class CGKeyEventPoster: KeyEventPosting {
    /// Marker on every event we post, so our own listen tap can ignore them.
    public nonisolated static let sourceUserData: Int64 = 0x464E_4550 // "FNEP"

    /// CGEvent's keyboardSetUnicodeString handles at most 20 UTF-16 units per event.
    public nonisolated static let maxUnitsPerEvent = 20

    private let source: CGEventSource

    public init() throws {
        guard let source = CGEventSource(stateID: .combinedSessionState) else {
            throw KeyEventPostingError.eventSourceUnavailable
        }
        source.userData = Self.sourceUserData
        self.source = source
    }

    public func postPasteShortcut() throws {
        let keyCode = KeyCodeResolver.pasteKeyCode()
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else { throw KeyEventPostingError.eventCreationFailed }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    public func typeText(_ text: String, chunkDelay: TimeInterval) async throws {
        for piece in TextChunker.pieces(text, maxUnits: Self.maxUnitsPerEvent) {
            switch piece {
            case .newline:
                try postKey(UInt16(kVK_Return))
            case .text(let units):
                try postUnicode(units)
            }
            if chunkDelay > 0 {
                try await Task.sleep(for: .seconds(chunkDelay))
            }
        }
    }

    private func postKey(_ keyCode: UInt16) throws {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else { throw KeyEventPostingError.eventCreationFailed }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func postUnicode(_ units: [UInt16]) throws {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
        else { throw KeyEventPostingError.eventCreationFailed }
        var units = units
        down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
        up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}

/// Splits text into typing-sized pieces without breaking surrogate pairs; newlines become Return keys.
public enum TextChunker {
    public enum Piece: Equatable, Sendable {
        case text([UInt16])
        case newline
    }

    public static func pieces(_ text: String, maxUnits: Int) -> [Piece] {
        precondition(maxUnits >= 2, "a chunk must fit a surrogate pair")
        var result: [Piece] = []
        var current: [UInt16] = []
        func flush() {
            if !current.isEmpty { result.append(.text(current)); current = [] }
        }
        for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
            if scalar == "\n" || scalar == "\r" {
                flush()
                result.append(.newline)
                continue
            }
            let units = Array(String(scalar).utf16)
            if current.count + units.count > maxUnits { flush() }
            current.append(contentsOf: units)
        }
        flush()
        return result
    }
}

/// Finds the virtual key code that produces a given character in the *current* keyboard layout.
/// ⌘V is matched by the receiving app via the layout's "command" table, so on Russian layouts
/// key code 9 (ANSI "V") already works; Dvorak/Colemak-style layouts move the letter, which is
/// why we look it up instead of hardcoding 9.
public enum KeyCodeResolver {
    public static func pasteKeyCode() -> UInt16 {
        keyCode(for: "v") ?? KeyCode.v
    }

    /// Searches command-modified first (what menu shortcuts use), then unmodified. nil if not found.
    public static func keyCode(for character: Character) -> UInt16? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let dataPtr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = unsafeBitCast(dataPtr, to: CFData.self) as Data
        let target = String(character).lowercased()
        let commandState = UInt32((cmdKey >> 8) & 0xFF)
        for modifierState in [commandState, 0] {
            for code in UInt16(0)..<128 {
                if translate(data: data, keyCode: code, modifierState: modifierState)?.lowercased() == target {
                    return code
                }
            }
        }
        return nil
    }

    private static func translate(data: Data, keyCode: UInt16, modifierState: UInt32) -> String? {
        data.withUnsafeBytes { raw -> String? in
            guard let base = raw.baseAddress else { return nil }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            var deadKeyState: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(
                layout, keyCode, UInt16(kUCKeyActionDisplay), modifierState, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, chars.count, &length, &chars
            )
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: chars, count: length)
        }
    }
}
