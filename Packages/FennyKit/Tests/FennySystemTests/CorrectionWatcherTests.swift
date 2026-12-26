import AppKit
import CoreGraphics
import Foundation
import FennyCore
import Testing
@testable import FennySystem

/// Returns the scripted reads in order, then repeats the last one; `current` can be changed live.
private final class FakeReader: FocusedTextReading, @unchecked Sendable {
    private let lock = NSLock()
    private var reads: [FocusedText]
    private var _count = 0

    init(_ reads: [FocusedText]) { self.reads = reads }

    var count: Int { lock.lock(); defer { lock.unlock() }; return _count }

    /// Replaces what every following read returns.
    func set(_ value: FocusedText) {
        lock.lock(); defer { lock.unlock() }
        reads = [value]
    }

    func read(pid: pid_t) -> FocusedText {
        lock.lock(); defer { lock.unlock() }
        _count += 1
        return reads.count > 1 ? reads.removeFirst() : (reads.first ?? .unavailable)
    }
}

private let fastTiming = CorrectionWatcher.Timing(
    baselineInterval: 0.01, baselineTimeout: 0.1, watchInterval: 0.02, watchTimeout: 2, settle: 0.1)

@MainActor
private func waitUntilIdle(_ watcher: CorrectionWatcher, timeout: TimeInterval = 3) async {
    let deadline = Date().addingTimeInterval(timeout)
    while watcher.isWatching, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
}

/// Waits until the reader has served at least `reads` more reads.
private func waitForReads(_ reader: FakeReader, _ reads: Int, timeout: TimeInterval = 2) async {
    let target = reader.count + reads
    let deadline = Date().addingTimeInterval(timeout)
    while reader.count < target, Date() < deadline { try? await Task.sleep(for: .milliseconds(2)) }
}

private let log = FennyLog(directory: FileManager.default.temporaryDirectory
    .appendingPathComponent("correction-watcher-tests-\(UUID().uuidString)"))

private let t = "у меня есть приложение Fanny"
private let fenny = CorrectionCandidate(old: "Fanny", new: "Fenny")

@MainActor @Suite struct CorrectionWatcherTests {
    @Test func baselineNeverFoundGivesNoCallback() async {
        let reader = FakeReader([.text("совсем другой текст")])
        let watcher = CorrectionWatcher(reader: reader, timing: fastTiming, isFrontmost: { _ in true },
                                        isKnownWord: { _ in false }, log: log)
        var committed: [CorrectionCandidate] = []
        watcher.start(insertedText: t, targetPID: 1, isKnownPair: { _, _ in false }, onCommit: { committed.append($0) })
        #expect(watcher.isWatching)
        await waitUntilIdle(watcher)
        #expect(!watcher.isWatching)
        #expect(committed.isEmpty)
    }

    @Test func pauseMidEditNeverCommits() async {
        let reader = FakeReader([.unavailable, .text("Привет"), .text(t), .text(t),
                                 .text("у меня есть приложение Fnny")])
        var timing = fastTiming
        timing.watchTimeout = 0.6
        let watcher = CorrectionWatcher(reader: reader, timing: timing, isFrontmost: { _ in true },
                                        isKnownWord: { _ in false }, log: log)
        var committed: [CorrectionCandidate] = []
        watcher.start(insertedText: t, targetPID: 1, isKnownPair: { _, _ in false }, onCommit: { committed.append($0) })
        try? await Task.sleep(for: .milliseconds(200))
        reader.set(.text("у меня есть приложение Fenny"))  // fixed, then the user just sits there
        await waitUntilIdle(watcher)
        #expect(!watcher.isWatching)
        #expect(committed.isEmpty)
    }

    @Test func enterAfterFixCommits() async {
        let reader = FakeReader([.text(t), .text("у меня есть приложение Fnny"), .text("у меня есть приложение Fenny")])
        let watcher = CorrectionWatcher(reader: reader, timing: fastTiming, isFrontmost: { _ in true },
                                        isKnownWord: { _ in false }, log: log)
        var committed: [CorrectionCandidate] = []
        watcher.start(insertedText: t, targetPID: 1, isKnownPair: { _, _ in false }, onCommit: { committed.append($0) })
        try? await Task.sleep(for: .milliseconds(300))  // «Fenny» has been there for well over `settle`
        #expect(committed.isEmpty)
        watcher.returnKeyPressed()
        await waitUntilIdle(watcher)
        #expect(committed == [fenny])
    }

    @Test func enterRightAfterPartialEditUsesTheReadAfterEnter() async {
        let reader = FakeReader([.text(t)])
        var timing = fastTiming
        timing.settle = 0.3
        let watcher = CorrectionWatcher(reader: reader, timing: timing, isFrontmost: { _ in true },
                                        isKnownWord: { _ in false }, log: log)
        var committed: [CorrectionCandidate] = []
        watcher.start(insertedText: t, targetPID: 1, isKnownPair: { _, _ in false }, onCommit: { committed.append($0) })
        try? await Task.sleep(for: .milliseconds(100))
        watcher.keyActivity()
        reader.set(.text("у меня есть приложение Fnny"))
        await waitForReads(reader, 2)
        // Mid-typing state seen a moment ago; the user finishes the word and presses Enter at once.
        watcher.keyActivity()
        reader.set(.text("у меня есть приложение Fenny"))
        watcher.returnKeyPressed()
        await waitUntilIdle(watcher)
        #expect(committed == [fenny])
    }

    /// Types «Fenn», pauses, then «y» + Return within 150 ms in a chat: the message is sent at once.
    /// «Fenn» was read before the last key — never learned.
    @Test func halfTypedWordIsNotLearnedOnReturn() async {
        let reader = FakeReader([.text(t)])
        let watcher = CorrectionWatcher(reader: reader, timing: fastTiming, isFrontmost: { _ in true },
                                        isKnownWord: { _ in false }, log: log)
        var committed: [CorrectionCandidate] = []
        watcher.start(insertedText: t, targetPID: 1, isKnownPair: { _, _ in false }, onCommit: { committed.append($0) })
        try? await Task.sleep(for: .milliseconds(50))
        watcher.keyActivity()
        reader.set(.text("у меня есть приложение Fenn"))
        try? await Task.sleep(for: .milliseconds(400))  // the pause: «Fenn» read many times, settled
        watcher.keyActivity()  // «y» (the app hasn't been read since)
        reader.set(.text(""))  // Return sends the message
        watcher.returnKeyPressed()
        await waitUntilIdle(watcher)
        #expect(committed.isEmpty)
    }

    /// Normal flow: fix, a pause, Return — learned.
    @Test func fixPauseEnterLearns() async {
        let reader = FakeReader([.text(t)])
        let watcher = CorrectionWatcher(reader: reader, timing: fastTiming, isFrontmost: { _ in true },
                                        isKnownWord: { _ in false }, log: log)
        var committed: [CorrectionCandidate] = []
        watcher.start(insertedText: t, targetPID: 1, isKnownPair: { _, _ in false }, onCommit: { committed.append($0) })
        try? await Task.sleep(for: .milliseconds(50))
        watcher.keyActivity()
        reader.set(.text("у меня есть приложение Fenny"))
        try? await Task.sleep(for: .milliseconds(300))
        reader.set(.text(""))  // Return sends it
        watcher.returnKeyPressed()
        await waitUntilIdle(watcher)
        #expect(committed == [fenny])
    }

    @Test func vanishRightAfterTypingGivesNothing() async {
        let reader = FakeReader([.text(t)])
        let watcher = CorrectionWatcher(reader: reader, timing: fastTiming, isFrontmost: { _ in true },
                                        isKnownWord: { _ in false }, log: log)
        var committed: [CorrectionCandidate] = []
        watcher.start(insertedText: t, targetPID: 1, isKnownPair: { _, _ in false }, onCommit: { committed.append($0) })
        try? await Task.sleep(for: .milliseconds(50))
        reader.set(.text("у меня есть приложение Fenn"))
        try? await Task.sleep(for: .milliseconds(300))
        watcher.keyActivity()  // «y», then Send clicked before the next read
        reader.set(.text(""))
        await waitUntilIdle(watcher)
        #expect(committed.isEmpty)
    }

    @Test func vanishAfterSettledCandidateCommits() async {
        let reader = FakeReader([.text(t), .text("у меня есть приложение Fenny")])
        let watcher = CorrectionWatcher(reader: reader, timing: fastTiming, isFrontmost: { _ in true },
                                        isKnownWord: { _ in false }, log: log)
        var committed: [CorrectionCandidate] = []
        watcher.start(insertedText: t, targetPID: 1, isKnownPair: { _, _ in false }, onCommit: { committed.append($0) })
        try? await Task.sleep(for: .milliseconds(300))
        reader.set(.text(""))  // sent: the field is empty
        await waitUntilIdle(watcher)
        #expect(committed == [fenny])
    }

    @Test func knownPairIsNotCommitted() async {
        let reader = FakeReader([.text(t), .text("у меня есть приложение Fenny")])
        let watcher = CorrectionWatcher(reader: reader, timing: fastTiming, isFrontmost: { _ in true },
                                        isKnownWord: { _ in false }, log: log)
        var committed: [CorrectionCandidate] = []
        watcher.start(insertedText: t, targetPID: 1, isKnownPair: { $0 == "Fanny" && $1 == "Fenny" },
                      onCommit: { committed.append($0) })
        try? await Task.sleep(for: .milliseconds(300))
        watcher.returnKeyPressed()
        try? await Task.sleep(for: .milliseconds(300))
        watcher.cancel()
        #expect(committed.isEmpty)
    }

    /// Spelling gate: a fix to a real word (grammar, typo) is never learned, and the watch goes on —
    /// a later fix to a name in the same text still counts.
    @Test func realWordFixIsSkippedAndTheWatchGoesOn() async {
        let u = "я сделал это с Кира"
        let reader = FakeReader([.text(u), .text("я сделаю это с Кира")])
        let known: Set<String> = ["я", "сделал", "сделаю", "это", "с", "кира"]
        let watcher = CorrectionWatcher(reader: reader, timing: fastTiming, isFrontmost: { _ in true },
                                        isKnownWord: { known.contains($0.lowercased()) }, log: log)
        var committed: [CorrectionCandidate] = []
        watcher.start(insertedText: u, targetPID: 1, isKnownPair: { _, _ in false }, onCommit: { committed.append($0) })
        try? await Task.sleep(for: .milliseconds(200))
        watcher.returnKeyPressed()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(committed.isEmpty)
        #expect(watcher.isWatching)
        reader.set(.text("я сделал это с Киря"))
        try? await Task.sleep(for: .milliseconds(200))
        watcher.returnKeyPressed()
        await waitUntilIdle(watcher)
        #expect(committed == [CorrectionCandidate(old: "Кира", new: "Киря")])
    }

    @Test func unknownWordFixIsLearned() async {
        let u = "Фуччи макачи"
        let reader = FakeReader([.text(u), .text("Фуччи маккккачи")])
        let watcher = CorrectionWatcher(reader: reader, timing: fastTiming, isFrontmost: { _ in true },
                                        isKnownWord: { $0 == "макачи" }, log: log)
        var committed: [CorrectionCandidate] = []
        watcher.start(insertedText: u, targetPID: 1, isKnownPair: { _, _ in false }, onCommit: { committed.append($0) })
        try? await Task.sleep(for: .milliseconds(200))
        watcher.returnKeyPressed()
        await waitUntilIdle(watcher)
        #expect(committed == [CorrectionCandidate(old: "макачи", new: "маккккачи")])
    }

    @Test func returnWhileNotWatchingIsIgnored() async {
        let watcher = CorrectionWatcher(reader: FakeReader([.text(t)]), timing: fastTiming,
                                        isFrontmost: { _ in true },
                                        isKnownWord: { _ in false }, log: log)
        watcher.returnKeyPressed()
        #expect(!watcher.isWatching)
    }

    @Test func secureFieldStops() async {
        let reader = FakeReader([.secure])
        let watcher = CorrectionWatcher(reader: reader, timing: fastTiming, isFrontmost: { _ in true },
                                        isKnownWord: { _ in false }, log: log)
        var committed = 0
        watcher.start(insertedText: "пароль", targetPID: 1, isKnownPair: { _, _ in false }, onCommit: { _ in committed += 1 })
        await waitUntilIdle(watcher, timeout: 1)
        #expect(!watcher.isWatching)
        #expect(reader.count == 1)
        #expect(committed == 0)
    }

    @Test func threeFailedReadsStop() async {
        let reader = FakeReader([.text(t), .unavailable])
        let watcher = CorrectionWatcher(reader: reader, timing: fastTiming, isFrontmost: { _ in true },
                                        isKnownWord: { _ in false }, log: log)
        watcher.start(insertedText: t, targetPID: 1, isKnownPair: { _, _ in false }, onCommit: { _ in })
        await waitUntilIdle(watcher, timeout: 1)
        #expect(!watcher.isWatching)
        #expect(reader.count == 4)
    }

    @Test func appLeavingFrontStops() async {
        let reader = FakeReader([.text(t), .text("у меня есть приложение Fenny")])
        final class Front { var value = true }
        let front = Front()
        let watcher = CorrectionWatcher(reader: reader, timing: fastTiming, isFrontmost: { _ in front.value },
                                        isKnownWord: { _ in false }, log: log)
        var committed = 0
        watcher.start(insertedText: t, targetPID: 1, isKnownPair: { _, _ in false }, onCommit: { _ in committed += 1 })
        try? await Task.sleep(for: .milliseconds(50))
        front.value = false
        await waitUntilIdle(watcher, timeout: 1)
        #expect(!watcher.isWatching)
        #expect(committed == 0)
    }

    @Test func cancelStopsWithoutCallback() async {
        let reader = FakeReader([.text(t), .text("у меня есть приложение Fenny")])
        let watcher = CorrectionWatcher(reader: reader, timing: fastTiming, isFrontmost: { _ in true },
                                        isKnownWord: { _ in false }, log: log)
        var committed = 0
        watcher.start(insertedText: t, targetPID: 1, isKnownPair: { _, _ in false }, onCommit: { _ in committed += 1 })
        watcher.cancel()
        watcher.returnKeyPressed()
        #expect(!watcher.isWatching)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(committed == 0)
    }
}

/// The real spell checker: only where the system has ru/en dictionaries (skipped otherwise).
@MainActor @Suite struct SpellingDictionaryTests {
    @Test(.enabled(if: Set(NSSpellChecker.shared.availableLanguages).isSuperset(of: ["ru", "en"])))
    func realWordsAreKnownMadeUpOnesAreNot() {
        let dictionary = SpellingDictionary()
        #expect(dictionary.isKnown("сделаю"))
        #expect(dictionary.isKnown("Москве"))
        #expect(dictionary.isKnown("there"))
        #expect(!dictionary.isKnown("маккккачи"))
        #expect(!dictionary.isKnown("Зорглубикс"))
        #expect(!dictionary.isKnown("Zorglubbix"))
        // Mixed alphabets or no letters: never a dictionary word.
        #expect(!dictionary.isKnown("Fennyя"))
        #expect(!dictionary.isKnown("123"))
    }
}

@Suite struct FocusedTextReaderTests {
    @Test func capsAroundFocus() {
        let reader = FocusedTextReader(maxCharacters: 10)
        let text = "0123456789abcdefghij"
        #expect(reader.capped(text, around: nil) == "abcdefghij")
        #expect(reader.capped(text, around: CFRange(location: 0, length: 0)) == "0123456789")
        #expect(reader.capped(text, around: CFRange(location: 10, length: 0)) == "56789abcde")
        #expect(reader.capped("short", around: nil) == "short")
    }

    @Test func windowAroundFocus() {
        let reader = FocusedTextReader(maxCharacters: 10)
        func pair(_ r: CFRange) -> [Int] { [r.location, r.length] }
        #expect(pair(reader.window(length: 5, around: nil)) == [0, 5])
        #expect(pair(reader.window(length: 20, around: nil)) == [10, 10])
        #expect(pair(reader.window(length: 20, around: CFRange(location: 0, length: 0))) == [0, 10])
        #expect(pair(reader.window(length: 20, around: CFRange(location: 10, length: 0))) == [5, 10])
        #expect(pair(reader.window(length: 20, around: CFRange(location: 99, length: 0))) == [10, 10])
    }

    @Test func unknownProcessIsUnavailable() {
        // pid 0 is the kernel: no AX app, nothing readable (also without Accessibility permission).
        #expect(FocusedTextReader().read(pid: 0) == .unavailable)
    }
}

@Suite struct ReturnKeySignalTests {
    private func key(_ code: CGKeyCode, down: Bool = true, flags: CGEventFlags = [], ours: Bool = false) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        event.flags = flags
        if ours { event.setIntegerValueField(.eventSourceUserData, value: CGKeyEventPoster.sourceUserData) }
        return event
    }

    @Test func returnAndEnterCount() {
        #expect(HotkeyMonitor.isReturnKeyDown(key(36), type: .keyDown))
        #expect(HotkeyMonitor.isReturnKeyDown(key(76), type: .keyDown))
        #expect(HotkeyMonitor.isReturnKeyDown(key(36, flags: .maskCommand), type: .keyDown))
    }

    @Test func otherKeysShiftReturnOursAndKeyUpDont() {
        #expect(!HotkeyMonitor.isReturnKeyDown(key(0), type: .keyDown))
        #expect(!HotkeyMonitor.isReturnKeyDown(key(36, flags: .maskShift), type: .keyDown))
        #expect(!HotkeyMonitor.isReturnKeyDown(key(36, ours: true), type: .keyDown))
        #expect(!HotkeyMonitor.isReturnKeyDown(key(36, down: false), type: .keyUp))
    }

    @Test func typingKeysCountOnlyOnKeyDownAndNotReturn() {
        #expect(HotkeyMonitor.isTypingKeyDown(key(0), type: .keyDown))
        #expect(HotkeyMonitor.isTypingKeyDown(key(36, flags: .maskShift), type: .keyDown))
        #expect(!HotkeyMonitor.isTypingKeyDown(key(36), type: .keyDown))
        #expect(!HotkeyMonitor.isTypingKeyDown(key(0, ours: true), type: .keyDown))
        #expect(!HotkeyMonitor.isTypingKeyDown(key(0, down: false), type: .keyUp))
    }
}
