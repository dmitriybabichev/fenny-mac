import AppKit
import Testing
@testable import FennySystem

/// Records what the pasteboard held at paste time; can simulate another app writing meanwhile.
@MainActor
private final class FakePoster: KeyEventPosting {
    let pasteboard: NSPasteboard
    var pasteCount = 0
    var stringAtPaste: String?
    var typesAtPaste: [NSPasteboard.PasteboardType] = []
    var typed: [String] = []
    var clobberWith: String?

    init(pasteboard: NSPasteboard) { self.pasteboard = pasteboard }

    func postPasteShortcut() throws {
        pasteCount += 1
        stringAtPaste = pasteboard.string(forType: .string)
        typesAtPaste = pasteboard.pasteboardItems?.first?.types ?? []
        if let clobberWith {
            pasteboard.clearContents()
            pasteboard.setString(clobberWith, forType: .string)
        }
    }

    func typeText(_ text: String, chunkDelay: TimeInterval) async throws {
        typed.append(text)
    }
}

private let customType = NSPasteboard.PasteboardType("com.fenny.test.custom")

@MainActor
private func makePasteboard() -> NSPasteboard {
    NSPasteboard(name: NSPasteboard.Name("com.fenny.test.\(UUID().uuidString)"))
}

@MainActor
private func seed(_ pb: NSPasteboard) {
    pb.clearContents()
    let item = NSPasteboardItem()
    item.setString("old text", forType: .string)
    item.setData(Data([1, 2, 3]), forType: customType)
    pb.writeObjects([item])
}

@MainActor
private func makeInserter(_ pb: NSPasteboard, poster: FakePoster, options: TextInserter.Options,
                          canPost: Bool = true) -> TextInserter {
    TextInserter(options: options, pasteboard: pb, poster: { poster }, canPostEvents: { canPost })
}

@Suite @MainActor struct TextInserterTests {
    var fast: TextInserter.Options { .init(pasteSettleDelay: 0.01) }

    @Test func pastesAndRestoresClipboard() async throws {
        let pb = makePasteboard(); defer { pb.releaseGlobally() }
        seed(pb)
        let poster = FakePoster(pasteboard: pb)
        let inserter_ = makeInserter(pb, poster: poster, options: fast)
        try await inserter_.insert("привет мир")
        await inserter_.pendingRestore?.value

        #expect(poster.pasteCount == 1)
        #expect(poster.stringAtPaste == "привет мир")
        #expect(poster.typesAtPaste.contains(.transient))
        #expect(poster.typesAtPaste.contains(.concealed))
        #expect(pb.string(forType: .string) == "old text")
        #expect(pb.pasteboardItems?.first?.data(forType: customType) == Data([1, 2, 3]))
    }

    @Test func doesNotRestoreIfSomeoneElseWroteMeanwhile() async throws {
        let pb = makePasteboard(); defer { pb.releaseGlobally() }
        seed(pb)
        let poster = FakePoster(pasteboard: pb)
        poster.clobberWith = "from another app"
        let inserter_ = makeInserter(pb, poster: poster, options: fast)
        try await inserter_.insert("hello")
        await inserter_.pendingRestore?.value
        #expect(pb.string(forType: .string) == "from another app")
    }

    @Test func restoresClipboardEvenWhenCancelledDuringSettle() async throws {
        let pb = makePasteboard(); defer { pb.releaseGlobally() }
        seed(pb)
        let poster = FakePoster(pasteboard: pb)
        let inserter = makeInserter(pb, poster: poster, options: .init(pasteSettleDelay: 0.15))
        let insertion = Task { try await inserter.insert("hello") }
        // Let ⌘V go out, then cancel the dictation (Esc / settings change) while the settle wait runs.
        try await Task.sleep(for: .milliseconds(30))
        #expect(poster.pasteCount == 1)
        insertion.cancel()
        _ = try? await insertion.value
        await inserter.pendingRestore?.value
        #expect(pb.string(forType: .string) == "old text", "the user's clipboard must come back after the target read ours")
    }

    @Test func insertReturnsBeforeClipboardRestore() async throws {
        // Regression: insert() used to await the 0.6 s settle, so the HUD stayed on "inserting"
        // well after the text had appeared in the target app.
        let pb = makePasteboard(); defer { pb.releaseGlobally() }
        seed(pb)
        let poster = FakePoster(pasteboard: pb)
        let inserter = makeInserter(pb, poster: poster, options: .init(pasteSettleDelay: 0.5))
        let start = Date()
        try await inserter.insert("hello")
        #expect(Date().timeIntervalSince(start) < 0.2)
        await inserter.pendingRestore?.value
        #expect(pb.string(forType: .string) == "old text")
    }

    @Test func restoreDisabledLeavesTextOnClipboard() async throws {
        let pb = makePasteboard(); defer { pb.releaseGlobally() }
        seed(pb)
        let poster = FakePoster(pasteboard: pb)
        var options = fast
        options.restoreClipboard = false
        let inserter_ = makeInserter(pb, poster: poster, options: options)
        try await inserter_.insert("hello")
        await inserter_.pendingRestore?.value
        #expect(pb.string(forType: .string) == "hello")
    }

    @Test func restoresEmptyClipboardAsEmpty() async throws {
        let pb = makePasteboard(); defer { pb.releaseGlobally() }
        pb.clearContents()
        let poster = FakePoster(pasteboard: pb)
        let inserter_ = makeInserter(pb, poster: poster, options: fast)
        try await inserter_.insert("hello")
        await inserter_.pendingRestore?.value
        #expect(pb.pasteboardItems?.isEmpty ?? true)
    }

    @Test func appendSpaceOption() async throws {
        let pb = makePasteboard(); defer { pb.releaseGlobally() }
        let poster = FakePoster(pasteboard: pb)
        var options = fast
        options.appendSpace = true
        let inserter_ = makeInserter(pb, poster: poster, options: options)
        try await inserter_.insert("hello")
        await inserter_.pendingRestore?.value
        #expect(poster.stringAtPaste == "hello ")
    }

    @Test func typeModeUsesTyping() async throws {
        let pb = makePasteboard(); defer { pb.releaseGlobally() }
        seed(pb)
        let poster = FakePoster(pasteboard: pb)
        var options = fast
        options.mode = .type
        let inserter_ = makeInserter(pb, poster: poster, options: options)
        try await inserter_.insert("typed")
        await inserter_.pendingRestore?.value
        #expect(poster.typed == ["typed"])
        #expect(poster.pasteCount == 0)
        #expect(pb.string(forType: .string) == "old text", "typing never touches the clipboard")
    }

    @Test func missingAccessibilityRefuses() async {
        let pb = makePasteboard(); defer { pb.releaseGlobally() }
        let poster = FakePoster(pasteboard: pb)
        let inserter = makeInserter(pb, poster: poster, options: fast, canPost: false)
        await #expect(throws: TextInserter.InsertError.accessibilityNotGranted) { try await inserter.insert("x") }
    }

    @Test func emptyTextRefuses() async {
        let pb = makePasteboard(); defer { pb.releaseGlobally() }
        let inserter = makeInserter(pb, poster: FakePoster(pasteboard: pb), options: fast)
        await #expect(throws: TextInserter.InsertError.emptyText) { try await inserter.insert("") }
    }
}

@Suite @MainActor struct ClipboardRestorePolicyTests {
    var fast: TextInserter.Options { .init(pasteSettleDelay: 0.01) }

    @Test func defaultSettleDelayCoversSlowApps() {
        #expect(TextInserter.Options().pasteSettleDelay >= 0.5)
    }

    @Test func restoredItemsAreMarkedTransientAndKeepTheirTypes() async throws {
        let pb = makePasteboard(); defer { pb.releaseGlobally() }
        seed(pb)
        let poster = FakePoster(pasteboard: pb)
        let inserter_ = makeInserter(pb, poster: poster, options: fast)
        try await inserter_.insert("текст")
        await inserter_.pendingRestore?.value
        let item = try #require(pb.pasteboardItems?.first)
        #expect(item.string(forType: .string) == "old text")
        #expect(item.data(forType: customType) == Data([1, 2, 3]))
        #expect(item.types.contains(.transient), "clipboard managers must not record the old item twice")
        #expect(!item.types.contains(.concealed))
    }

    @Test func concealedContentIsClearedNotRestored() async throws {
        let pb = makePasteboard(); defer { pb.releaseGlobally() }
        pb.clearContents()
        let secret = NSPasteboardItem()
        secret.setString("hunter2", forType: .string)
        secret.setData(Data(), forType: .concealed)
        pb.writeObjects([secret])
        let poster = FakePoster(pasteboard: pb)
        let inserter_ = makeInserter(pb, poster: poster, options: fast)
        try await inserter_.insert("текст")
        await inserter_.pendingRestore?.value
        #expect(poster.stringAtPaste == "текст")
        #expect(pb.string(forType: .string) == nil, "neither the password nor the dictation stays on the clipboard")
    }

    @Test func oversizedClipboardIsNotSnapshotted() async throws {
        let pb = makePasteboard(); defer { pb.releaseGlobally() }
        pb.clearContents()
        let big = NSPasteboardItem()
        big.setData(Data(count: 2_000), forType: customType)
        pb.writeObjects([big])
        #expect(PasteboardSnapshot.capture(pb, maxBytes: 1_000) == nil)
        #expect(PasteboardSnapshot.capture(pb, maxBytes: 4_000)?.byteCount == 2_000)

        var options = fast
        options.maxSnapshotBytes = 1_000
        let poster = FakePoster(pasteboard: pb)
        let inserter_ = makeInserter(pb, poster: poster, options: options)
        try await inserter_.insert("текст")
        await inserter_.pendingRestore?.value
        #expect(pb.string(forType: .string) == "текст", "no snapshot → nothing to put back")
    }
}

@Suite @MainActor struct PasteboardSnapshotTests {
    @Test func captureAndRestoreMultipleItems() {
        let pb = makePasteboard(); defer { pb.releaseGlobally() }
        pb.clearContents()
        let a = NSPasteboardItem(); a.setString("one", forType: .string)
        let b = NSPasteboardItem(); b.setData(Data([9]), forType: customType)
        pb.writeObjects([a, b])
        let snapshot = PasteboardSnapshot.capture(pb)
        #expect(snapshot.items.count == 2)
        #expect(snapshot.changeCount == pb.changeCount)

        pb.writeTransientText("temp")
        #expect(pb.pasteboardItems?.count == 1)
        snapshot.restore(to: pb)
        let items = pb.pasteboardItems ?? []
        #expect(items.count == 2)
        #expect(items[0].string(forType: .string) == "one")
        #expect(items[1].data(forType: customType) == Data([9]))
    }

    @Test func emptySnapshot() {
        let pb = makePasteboard(); defer { pb.releaseGlobally() }
        pb.clearContents()
        let snapshot = PasteboardSnapshot.capture(pb)
        #expect(snapshot.isEmpty)
        pb.setString("x", forType: .string)
        snapshot.restore(to: pb)
        #expect(pb.pasteboardItems?.isEmpty ?? true)
    }
}

@Suite struct TextChunkerTests {
    @Test func splitsAsciiIntoMaxUnits() {
        let text = String(repeating: "a", count: 45)
        let pieces = TextChunker.pieces(text, maxUnits: 20)
        #expect(pieces.count == 3)
        #expect(pieces.map { if case .text(let u) = $0 { u.count } else { -1 } } == [20, 20, 5])
    }

    @Test func doesNotSplitSurrogatePairs() {
        let text = String(repeating: "a", count: 19) + "😀" + "b"
        let pieces = TextChunker.pieces(text, maxUnits: 20)
        guard case .text(let first) = pieces[0], case .text(let second) = pieces[1] else {
            Issue.record("unexpected pieces \(pieces)"); return
        }
        #expect(first.count == 19)
        #expect(second == Array("😀b".utf16))
    }

    @Test func newlinesBecomeReturnKeys() {
        let pieces = TextChunker.pieces("a\nb\r\nc\n", maxUnits: 20)
        #expect(pieces == [.text(Array("a".utf16)), .newline, .text(Array("b".utf16)), .newline, .text(Array("c".utf16)), .newline])
    }

    @Test func emptyTextHasNoPieces() {
        #expect(TextChunker.pieces("", maxUnits: 20).isEmpty)
    }
}
