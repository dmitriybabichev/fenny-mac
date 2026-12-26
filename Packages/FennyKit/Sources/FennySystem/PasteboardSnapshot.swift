import AppKit

/// Full copy of a pasteboard's items (every type of every item) so it can be put back after we paste.
@MainActor
public struct PasteboardSnapshot {
    public struct Item {
        /// Types in declaration order with their data; types whose data could not be read are skipped.
        public var entries: [(type: NSPasteboard.PasteboardType, data: Data)]
    }

    public let items: [Item]
    /// `changeCount` at capture time; compare to detect that someone else wrote in between.
    public let changeCount: Int

    public var isEmpty: Bool { items.isEmpty }

    /// Content a password manager marked as secret (`org.nspasteboard.ConcealedType`). Such content
    /// is not put back: the manager clears it after N seconds only if the pasteboard was not touched,
    /// and a restore would both reset that timer and re-publish the secret.
    public var isConcealed: Bool {
        items.contains { item in item.entries.contains { $0.type == .concealed } }
    }

    /// Total bytes held.
    public var byteCount: Int { items.reduce(0) { $0 + $1.entries.reduce(0) { $0 + $1.data.count } } }

    /// Default cap for `capture(_:maxBytes:)`: plenty for text, rich text and screenshots, but not a
    /// 300 MB image copied from Photoshop (doubling that in memory just to put it back is not worth it).
    nonisolated public static let defaultMaxBytes = 16 << 20

    public static func capture(_ pasteboard: NSPasteboard) -> PasteboardSnapshot {
        capture(pasteboard, maxBytes: .max)!
    }

    /// nil when the content is larger than `maxBytes` (the caller then skips the restore).
    public static func capture(_ pasteboard: NSPasteboard, maxBytes: Int) -> PasteboardSnapshot? {
        var total = 0
        var items: [Item] = []
        for item in pasteboard.pasteboardItems ?? [] {
            var entries: [(type: NSPasteboard.PasteboardType, data: Data)] = []
            for type in item.types {
                guard let data = item.data(forType: type) else { continue }
                total += data.count
                if total > maxBytes { return nil }
                entries.append((type: type, data: data))
            }
            if !entries.isEmpty { items.append(Item(entries: entries)) }
        }
        return PasteboardSnapshot(items: items, changeCount: pasteboard.changeCount)
    }

    /// Clears the pasteboard and writes the captured items back. Returns the new changeCount.
    /// Markers the items carried (transient, concealed, …) go back with them; `markTransient` adds
    /// `org.nspasteboard.TransientType` so clipboard-history apps don't record the same item twice.
    @discardableResult
    public func restore(to pasteboard: NSPasteboard, markTransient: Bool = false) -> Int {
        pasteboard.clearContents()
        guard !items.isEmpty else { return pasteboard.changeCount }
        let objects = items.map { item in
            let pbItem = NSPasteboardItem()
            for entry in item.entries { pbItem.setData(entry.data, forType: entry.type) }
            if markTransient, !item.entries.contains(where: { $0.type == .transient }) {
                pbItem.setData(Data(), forType: .transient)
            }
            return pbItem
        }
        pasteboard.writeObjects(objects)
        return pasteboard.changeCount
    }
}

public extension NSPasteboard.PasteboardType {
    /// Clipboard managers (Paste, Maccy, Alfred...) skip items carrying these markers.
    static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
}

public extension NSPasteboard {
    /// Writes `text` as a single item marked transient + concealed. Returns the resulting changeCount.
    @MainActor
    @discardableResult
    func writeTransientText(_ text: String) -> Int {
        clearContents()
        declareTypes([.string, .transient, .concealed], owner: nil)
        setString(text, forType: .string)
        setData(Data(), forType: .transient)
        setData(Data(), forType: .concealed)
        return changeCount
    }
}
