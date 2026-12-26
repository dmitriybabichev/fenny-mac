import ApplicationServices
import Foundation

/// One read of an app's focused text element.
public enum FocusedText: Sendable, Equatable {
    case text(String)
    /// A password field: never read, the watch stops.
    case secure
    /// No focused element, no text, AX error or timeout.
    case unavailable
}

/// Reads the focused element's text of an app. Called off the main actor.
public protocol FocusedTextReading: Sendable {
    func read(pid: pid_t) -> FocusedText
}

/// Accessibility-based reader (learn-from-corrections). Goes through the app element:
/// the system-wide element fails with cannotComplete (-25204) from our process. The text stays in
/// memory with the caller and is never logged.
public struct FocusedTextReader: FocusedTextReading {
    /// Max characters returned; longer texts keep the part around the selection / insertion point.
    public let maxCharacters: Int
    public let messagingTimeout: Float

    public init(maxCharacters: Int = 20_000, messagingTimeout: Float = 0.25) {
        self.maxCharacters = maxCharacters
        self.messagingTimeout = messagingTimeout
    }

    public func read(pid: pid_t) -> FocusedText {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else { return .unavailable }
        let element = focusedRef as! AXUIElement
        AXUIElementSetMessagingTimeout(element, messagingTimeout)

        let secureRole = kAXSecureTextFieldSubrole as String  // "AXSecureTextField"
        if stringAttribute(element, kAXRoleAttribute) == secureRole
            || stringAttribute(element, kAXSubroleAttribute) == secureRole {
            return .secure
        }

        if let visible = rangeAttribute(element, kAXVisibleCharacterRangeAttribute), visible.length > 0,
           let text = string(element, for: visible) {
            return .text(capped(text, around: nil))
        }
        let selection = rangeAttribute(element, kAXSelectedTextRangeAttribute)
        // No visible range: a window of the text around the selection, so a long document is never
        // copied whole over AX.
        if let count = intAttribute(element, kAXNumberOfCharactersAttribute), count > 0,
           let text = string(element, for: window(length: count, around: selection)) {
            return .text(text)
        }
        guard let value = stringAttribute(element, kAXValueAttribute) else { return .unavailable }
        return .text(capped(value, around: selection))
    }

    // MARK: - Helpers

    /// At most `maxCharacters` of a `length`-long text, centered on `focus` (or the end when unknown).
    func window(length: Int, around focus: CFRange?) -> CFRange {
        guard length > maxCharacters else { return CFRange(location: 0, length: length) }
        let center = focus.map { min(max(0, $0.location), length) } ?? length
        let start = min(max(0, center - maxCharacters / 2), length - maxCharacters)
        return CFRange(location: start, length: maxCharacters)
    }

    /// Keeps at most `maxCharacters` (UTF-16 units) centered on `focus` (or the end when unknown).
    func capped(_ text: String, around focus: CFRange?) -> String {
        let ns = text as NSString
        guard ns.length > maxCharacters else { return text }
        let center = focus.map { min(max(0, $0.location), ns.length) } ?? ns.length
        var start = max(0, center - maxCharacters / 2)
        start = min(start, ns.length - maxCharacters)
        let range = ns.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: maxCharacters))
        return ns.substring(with: range)
    }

    private func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private func intAttribute(_ element: AXUIElement, _ attribute: String) -> Int? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return (ref as? NSNumber)?.intValue
    }

    private func rangeAttribute(_ element: AXUIElement, _ attribute: String) -> CFRange? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        let value = ref as! AXValue
        var range = CFRange()
        guard AXValueGetType(value) == .cfRange, AXValueGetValue(value, .cfRange, &range) else { return nil }
        return range
    }

    private func string(_ element: AXUIElement, for range: CFRange) -> String? {
        var range = range
        if range.length > maxCharacters {
            // Keep the tail of the visible part (where the prompt / insertion usually is).
            range = CFRange(location: range.location + range.length - maxCharacters, length: maxCharacters)
        }
        guard let param = AXValueCreate(.cfRange, &range) else { return nil }
        var ref: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXStringForRangeParameterizedAttribute as CFString, param, &ref) == .success else { return nil }
        return ref as? String
    }
}
