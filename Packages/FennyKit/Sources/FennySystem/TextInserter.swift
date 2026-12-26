import AppKit
import Carbon.HIToolbox
import FennyCore

/// Puts text at the cursor of the frontmost app.
///
/// Paste mode: snapshot the pasteboard → write the text (transient/concealed) → ⌘V → wait for the
/// target to consume it → restore the snapshot unless someone else changed the pasteboard meanwhile.
/// The wait has to cover the target actually reading the pasteboard: apps read it asynchronously in
/// their Paste handler, and a busy Electron/JetBrains/VM window can take several hundred ms; restoring
/// earlier makes them paste the *old* clipboard. Nothing signals the read, so the delay is the lever.
/// Not restored: content marked concealed (password managers; it is cleared instead) and content
/// bigger than `maxSnapshotBytes`.
/// Type mode: Unicode key events in chunks (for apps that block paste or when there's no pasteboard).
/// Secure Event Input is deliberately not checked: it only stops other processes from *reading*
/// keystrokes, posting ⌘V still works, and macOS sometimes leaves the flag on after its owner quit —
/// refusing on it broke every paste until a reboot.
@MainActor
public final class TextInserter: TextInserting {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        case paste, type
    }

    public struct Options: Sendable, Equatable {
        public var mode: Mode
        public var restoreClipboard: Bool
        /// Append a space after the text so the next dictation does not glue onto it.
        public var appendSpace: Bool
        /// How long to give the target app to read the pasteboard after ⌘V. Latency-free for the
        /// user (⌘V is already out), so it errs on the long side.
        public var pasteSettleDelay: TimeInterval
        public var typingChunkDelay: TimeInterval
        /// Clipboard content larger than this is not snapshotted (and so not restored).
        public var maxSnapshotBytes: Int

        public init(mode: Mode = .paste, restoreClipboard: Bool = true, appendSpace: Bool = false,
                    pasteSettleDelay: TimeInterval = 0.6, typingChunkDelay: TimeInterval = 0.004,
                    maxSnapshotBytes: Int = PasteboardSnapshot.defaultMaxBytes) {
            self.mode = mode
            self.restoreClipboard = restoreClipboard
            self.appendSpace = appendSpace
            self.pasteSettleDelay = pasteSettleDelay
            self.typingChunkDelay = typingChunkDelay
            self.maxSnapshotBytes = maxSnapshotBytes
        }
    }

    public enum InsertError: Error, LocalizedError, Equatable, Sendable {
        case emptyText
        case accessibilityNotGranted

        public var errorDescription: String? {
            switch self {
            case .emptyText: "Нечего вставлять."
            case .accessibilityNotGranted: "Нет доступа «Универсальный доступ» — вставка невозможна."
            }
        }
    }

    public var options: Options

    private let pasteboard: NSPasteboard
    private let poster: () throws -> any KeyEventPosting
    private let canPostEvents: @MainActor () -> Bool

    /// Production initializer: general pasteboard, CGEvent poster, real permission check.
    public convenience init(options: Options = Options()) {
        self.init(
            options: options,
            pasteboard: .general,
            poster: { try CGKeyEventPoster() },
            canPostEvents: { CGPreflightPostEventAccess() }
        )
    }

    /// Dependency-injecting initializer (tests, previews).
    public init(options: Options,
                pasteboard: NSPasteboard,
                poster: @escaping () throws -> any KeyEventPosting,
                canPostEvents: @escaping @MainActor () -> Bool = { true }) {
        self.options = options
        self.pasteboard = pasteboard
        self.poster = poster
        self.canPostEvents = canPostEvents
    }

    public func insert(_ text: String) async throws {
        guard !text.isEmpty else { throw InsertError.emptyText }
        guard canPostEvents() else { throw InsertError.accessibilityNotGranted }
        let payload = options.appendSpace ? text + " " : text
        let poster = try poster()
        switch options.mode {
        case .paste: try await paste(payload, using: poster)
        case .type: try await poster.typeText(payload, chunkDelay: options.typingChunkDelay)
        }
    }

    private func paste(_ text: String, using poster: any KeyEventPosting) async throws {
        let snapshot = options.restoreClipboard
            ? PasteboardSnapshot.capture(pasteboard, maxBytes: options.maxSnapshotBytes) : nil
        let ourChangeCount = pasteboard.writeTransientText(text)
        try poster.postPasteShortcut()
        // Settle + restore run in their own task: once ⌘V is out, cancelling the dictation (Esc,
        // settings change, quit) must not leave the dictated text on the user's clipboard.
        let pasteboard = self.pasteboard
        let delay = options.pasteSettleDelay
        // Not awaited: the text is already in the target app, so the dictation (and the HUD) can end
        // now; the clipboard comes back in the background. The changeCount guard keeps a newer paste safe.
        let restore = Task { @MainActor in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let snapshot else { return }
            // If another app wrote to the pasteboard while we waited, leave their content alone.
            guard pasteboard.changeCount == ourChangeCount else { return }
            if snapshot.isConcealed {
                // A password manager's secret: don't bring it back (that would defeat its auto-clear);
                // just take our text off the clipboard.
                pasteboard.clearContents()
            } else {
                snapshot.restore(to: pasteboard, markTransient: true)
            }
        }
        pendingRestore = restore
    }

    /// The background clipboard restore of the last paste (tests await it).
    public private(set) var pendingRestore: Task<Void, Never>?
}
