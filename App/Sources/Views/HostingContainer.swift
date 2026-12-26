import AppKit

/// A plain view that holds an `NSHostingView` for a panel we size and place ourselves.
///
/// An `NSHostingView` set directly as a window's `contentView` resizes that window on its own
/// (`updateAnimatedWindowSize`, after layout) — even with `sizingOptions = []`. In the HUD it fought our own
/// `setFrame` (SwiftUI anchored the panel at its left edge, we center it) and, on macOS 27.3, the two ran into
/// an endless constraint-update pass that AppKit ends with an exception: Fenny crashed right after a dictation.
/// Inside a container the hosting view only ever follows the window; the window has one owner, our code.
final class HostingContainer: NSView {
    init(_ hosted: NSView) {
        super.init(frame: hosted.frame)
        hosted.frame = bounds
        hosted.autoresizingMask = [.width, .height]
        addSubview(hosted)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
