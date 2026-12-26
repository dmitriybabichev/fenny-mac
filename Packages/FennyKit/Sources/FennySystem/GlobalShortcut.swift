import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// A system-wide key combination (e.g. ⌃⌥V) registered with `RegisterEventHotKey`.
///
/// Unlike the listen-only dictation tap, a registered hot key is consumed by the system (the
/// frontmost app never sees the keystroke) and needs no Input Monitoring permission.
@MainActor
public final class GlobalShortcut {
    public struct Combination: Sendable, Equatable {
        public var keyCode: UInt32
        /// Carbon modifier mask (`controlKey | optionKey`, …).
        public var modifiers: UInt32
        /// What to show in the UI ("⌃⌥V").
        public var display: String

        public init(keyCode: UInt32, modifiers: UInt32, display: String) {
            self.keyCode = keyCode
            self.modifiers = modifiers
            self.display = display
        }

        /// ⌃⌥V — free in macOS and the common editors, and close to ⌘V ("paste").
        public static let controlOptionV = Combination(
            keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey | optionKey), display: "⌃⌥V")
    }

    public let combination: Combination
    public var onPress: (() -> Void)?
    public private(set) var isRegistered = false

    private var hotKeyRef: EventHotKeyRef?
    private let id: UInt32

    private static var nextID: UInt32 = 1
    private static var registry: [UInt32: GlobalShortcut] = [:]
    private static var handlerInstalled = false

    public init(_ combination: Combination) {
        self.combination = combination
        id = Self.nextID
        Self.nextID += 1
    }

    /// Registers the hot key; false if another app already owns the combination.
    @discardableResult
    public func register() -> Bool {
        guard !isRegistered else { return true }
        Self.installHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x464E_5054), id: id) // "FNPT"
        let status = RegisterEventHotKey(combination.keyCode, combination.modifiers, hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        hotKeyRef = ref
        Self.registry[id] = self
        isRegistered = true
        return true
    }

    public func unregister() {
        guard isRegistered, let hotKeyRef else { return }
        UnregisterEventHotKey(hotKeyRef)
        self.hotKeyRef = nil
        Self.registry[id] = nil
        isRegistered = false
    }

    fileprivate static func fire(id: UInt32) {
        registry[id]?.onPress?()
    }

    private static func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), globalShortcutHandler, 1, &spec, nil, nil)
    }

    /// Waits (up to `timeout`) until ⌃ ⌥ ⇧ ⌘ are released, so a synthetic ⌘V posted right after a
    /// shortcut isn't combined with the modifiers the user is still holding.
    public static func waitForModifierRelease(timeout: TimeInterval = 1.5) async {
        let mask: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline,
              !CGEventSource.flagsState(.combinedSessionState).intersection(mask).isEmpty {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}

/// Carbon callback: delivered on the main thread (application event target).
private let globalShortcutHandler: EventHandlerUPP = { _, event, _ in
    guard let event else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
    guard status == noErr else { return status }
    let id = hotKeyID.id
    MainActor.assumeIsolated { GlobalShortcut.fire(id: id) }
    return noErr
}
