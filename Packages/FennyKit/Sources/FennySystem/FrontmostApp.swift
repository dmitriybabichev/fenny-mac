import AppKit

/// The app that had focus when the hotkey went down — the text's destination (history, per-app styles).
public struct FrontmostApp: Sendable, Equatable, Hashable, Codable {
    public var bundleID: String?
    public var name: String?
    public var processID: pid_t

    public init(bundleID: String?, name: String?, processID: pid_t) {
        self.bundleID = bundleID
        self.name = name
        self.processID = processID
    }

    /// Snapshot of the current frontmost application (nil if none, e.g. login window).
    @MainActor
    public static func current() -> FrontmostApp? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return FrontmostApp(bundleID: app.bundleIdentifier, name: app.localizedName, processID: app.processIdentifier)
    }

    /// Whether this app is still in front (so the paste lands where the user dictated).
    @MainActor
    public var isStillFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == processID
    }
}
