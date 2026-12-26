import AppKit
import FennyCore

/// Watches the field a dictation was pasted into and learns a misheard word the user fixed by hand once
/// the fix is committed — Return/Enter pressed, or the edited text sent/cleared — never on a pause
/// (detection rules: FennyCore/CorrectionDetector.swift).
/// Field text stays in memory only; logs carry states, never text, words or app names.
@MainActor
public final class CorrectionWatcher {
    public struct Timing: Sendable, Equatable {
        public var baselineInterval: TimeInterval
        public var baselineTimeout: TimeInterval
        public var watchInterval: TimeInterval
        public var watchTimeout: TimeInterval
        /// How long a candidate must have stood still before the text vanishing (Send clicked) commits it.
        public var settle: TimeInterval
        /// When Return came after the latest read, the confirming read starts this long after Return.
        public var confirmDelay: TimeInterval
        /// A read must start at least this long after a key went down to count as reflecting it.
        public var keyEcho: TimeInterval
        /// Failed reads in a row that end the watch.
        public var maxFailedReads: Int

        public init(baselineInterval: TimeInterval = 0.15, baselineTimeout: TimeInterval = 2,
                    watchInterval: TimeInterval = 0.2, watchTimeout: TimeInterval = 60,
                    settle: TimeInterval = 0.3, confirmDelay: TimeInterval = 0.1, keyEcho: TimeInterval = 0.05,
                    maxFailedReads: Int = 3) {
            self.baselineInterval = baselineInterval
            self.baselineTimeout = baselineTimeout
            self.watchInterval = watchInterval
            self.watchTimeout = watchTimeout
            self.settle = settle
            self.confirmDelay = confirmDelay
            self.keyEcho = keyEcho
            self.maxFailedReads = maxFailedReads
        }

        public static let standard = Timing()
    }

    private let reader: any FocusedTextReading
    private let timing: Timing
    private let isFrontmost: @MainActor (pid_t) -> Bool
    /// The spelling gate's dictionary: is this a real word? Called on the main actor only.
    private let isKnownWord: @MainActor (String) -> Bool
    private let log: FennyLog
    private var task: Task<Void, Never>?
    private var generation = 0
    private let clock = ContinuousClock()
    /// Return/Enter presses not yet handled by the loop (only while watching).
    private var pendingReturns: [ContinuousClock.Instant] = []
    /// When a key other than Return last went down (only while watching; the time only).
    private var lastKeyDown: ContinuousClock.Instant?

    /// - Parameters:
    ///   - isFrontmost: whether the target app is still in front (default: NSWorkspace).
    ///   - isKnownWord: whether a word is a real dictionary word (default: the system spell checker, ru/en).
    public init(reader: any FocusedTextReading = FocusedTextReader(),
                timing: Timing = .standard,
                isFrontmost: @escaping @MainActor (pid_t) -> Bool = CorrectionWatcher.isAppFrontmost,
                isKnownWord: (@MainActor (String) -> Bool)? = nil,
                log: FennyLog = .shared) {
        self.reader = reader
        self.timing = timing
        self.isFrontmost = isFrontmost
        self.isKnownWord = isKnownWord ?? { SpellingDictionary.shared.isKnown($0) }
        self.log = log
    }

    public static func isAppFrontmost(_ pid: pid_t) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    /// True while a watch runs.
    public var isWatching: Bool { task != nil }

    /// Starts watching `targetPID`'s focused field for edits of `insertedText`. Replaces a running
    /// watch. `onCommit` is called at most once, on the main actor, when the user commits a fix; pairs for
    /// which `isKnownPair` (old, new) returns true (already in the vocabulary, undone in this run) are skipped.
    public func start(insertedText: String, targetPID: pid_t,
                      isKnownPair: @escaping @MainActor (String, String) -> Bool,
                      onCommit: @escaping @MainActor (CorrectionCandidate) -> Void) {
        cancel()
        guard let detector = CorrectionDetector(insertedText: insertedText) else { return }
        generation += 1
        let generation = generation
        pendingReturns = []
        lastKeyDown = nil
        log.info("Correction watch: started")
        task = Task { [weak self] in
            await self?.run(detector: detector, pid: targetPID, isKnownPair: isKnownPair, onCommit: onCommit)
            guard let self, self.generation == generation else { return }
            self.task = nil
            self.pendingReturns = []
            self.lastKeyDown = nil
        }
    }

    /// A key other than Return went down (from the hotkey event tap). Cheap: only the time is kept —
    /// never which key. A candidate seen by a read that started before this is not final (half-typed).
    public func keyActivity() {
        guard task != nil else { return }
        lastKeyDown = clock.now
    }

    /// Return/Enter went down (from the hotkey event tap). Cheap: only notes the time; the loop reads the
    /// field off the main thread. Ignored when not watching.
    public func returnKeyPressed() {
        guard task != nil else { return }
        pendingReturns.append(clock.now)
    }

    /// Stops the running watch (another dictation started, the setting was turned off…).
    public func cancel() {
        guard let task else { return }
        task.cancel()
        self.task = nil
        pendingReturns = []
        lastKeyDown = nil
        generation += 1
        log.info("Correction watch: cancelled")
    }

    // MARK: - Loop

    private enum End: String {
        case noBaseline = "no baseline"
        case unreadable
        case leftApp = "target app left the front"
        case expired
        case ended = "ended without a fix"
    }

    private func run(detector: CorrectionDetector, pid: pid_t,
                     isKnownPair: @MainActor (String, String) -> Bool,
                     onCommit: @MainActor (CorrectionCandidate) -> Void) async {
        var detector = detector
        let started = clock.now
        func seconds(_ instant: ContinuousClock.Instant) -> TimeInterval {
            let d = instant - started
            return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        }
        func now() -> TimeInterval { seconds(clock.now) }

        // Baseline: wait for the paste to land.
        while true {
            guard !Task.isCancelled else { return }
            guard isFrontmost(pid) else { return finish(.leftApp) }
            let baseline = await Self.baseline(reader, pid: pid, detector: detector)
            guard !Task.isCancelled else { return }
            if case .secure = baseline { return finish(.unreadable) }
            if case .captured(let captured) = baseline {
                detector = captured
                break
            }
            guard now() < timing.baselineTimeout else { return finish(.noBaseline) }
            guard await sleep(timing.baselineInterval) else { return }
        }

        // Watch until the user commits a fix (Return, or the text is sent/cleared).
        let watchEnd = now() + timing.watchTimeout
        var tracker = CorrectionCommitTracker(settle: timing.settle, confirmDelay: timing.confirmDelay,
                                              keyEcho: timing.keyEcho)
        var failures = 0
        var nextRead = now() + timing.watchInterval
        pendingReturns = []
        // Spelling gate, on the main actor: the last candidate checked and its verdict, whether the
        // latest read's candidate was rejected by it, and whether a Return is waiting for a read to decide.
        var gate: (candidate: CorrectionCandidate, passes: Bool)?
        var latestGated = false
        var returnPending = false
        var skipLogged = false
        func logSkipped() {
            guard !skipLogged else { return }
            skipLogged = true
            log.info("Correction: skipped (known word)")
        }
        while true {
            // Wait for the next read, waking early for a Return.
            while now() < nextRead, pendingReturns.isEmpty {
                guard now() < watchEnd else { return finish(.expired) }
                guard await sleep(min(0.05, max(0.001, nextRead - now()))) else { return }
            }
            guard !Task.isCancelled else { return }
            if let lastKeyDown { tracker.keyDown(at: seconds(lastKeyDown)) }
            if !pendingReturns.isEmpty {
                let pressed = seconds(pendingReturns.removeFirst())
                // The user committed a fix the gate rejected: say so in the log (no words).
                if latestGated { logSkipped() } else { returnPending = true }
                switch tracker.returnPressed(at: pressed) {
                case .commit(let candidate): return commit(candidate, onCommit)
                case .readAgain(let at): nextRead = at
                case .keepWatching: break
                case .stop: return finish(.ended)
                }
                continue
            }
            guard now() < watchEnd else { return finish(.expired) }
            guard isFrontmost(pid) else { return finish(.leftApp) }
            let step = await Self.step(reader, pid: pid, detector: detector)
            guard !Task.isCancelled else { return }
            nextRead = now() + timing.watchInterval
            guard let (result, updated, readStarted) = step else {
                failures += 1
                if failures >= timing.maxFailedReads { return finish(.unreadable) }
                continue
            }
            if case .secure = result { return finish(.unreadable) }
            failures = 0
            detector = updated
            var current = result.observation
            if case .candidate(let c) = current, isKnownPair(c.old, c.new) { current = .noCandidate }
            latestGated = false
            if case .candidate(let c) = current {
                if gate?.candidate != c {
                    gate = (c, CorrectionDetector.passesSpellingGate(old: c.old, new: c.new, atSentenceStart: c.atSentenceStart,
                                                                         isKnownWord: isKnownWord))
                }
                if gate?.passes == false {
                    current = .noCandidate
                    latestGated = true
                }
            }
            if latestGated, returnPending { logSkipped() }
            returnPending = false
            // Keys that went down while the read ran make it stale.
            if let lastKeyDown { tracker.keyDown(at: seconds(lastKeyDown)) }
            switch tracker.observe(current, readStartedAt: seconds(readStarted)) {
            case .keepWatching: continue
            case .readAgain(let at): nextRead = at
            case .commit(let candidate): return commit(candidate, onCommit)
            case .stop: return finish(.ended)
            }
        }
    }

    private func commit(_ candidate: CorrectionCandidate, _ onCommit: @MainActor (CorrectionCandidate) -> Void) {
        log.info("Correction watch: committed")
        onCommit(candidate)
    }

    private func finish(_ end: End) {
        log.info("Correction watch: \(end.rawValue)")
    }

    /// False when cancelled.
    private func sleep(_ seconds: TimeInterval) async -> Bool {
        do {
            try await Task.sleep(for: .milliseconds(max(1, Int((seconds * 1000).rounded()))))
            return true
        } catch {
            return false
        }
    }

    // MARK: - Off-main work

    private enum StepResult: Sendable {
        case secure
        case observed(CorrectionObservation)
        var observation: CorrectionObservation {
            if case .observed(let o) = self { return o }
            return .vanished
        }
    }

    private enum BaselineResult: Sendable {
        case secure
        case notYet
        case captured(CorrectionDetector)
    }

    /// Reads and looks for the inserted text off the main actor.
    private nonisolated static func baseline(_ reader: any FocusedTextReading, pid: pid_t,
                                             detector: CorrectionDetector) async -> BaselineResult {
        await Task.detached(priority: .utility) { () -> BaselineResult in
            switch reader.read(pid: pid) {
            case .unavailable: return .notYet
            case .secure: return .secure
            case .text(let text):
                var detector = detector
                return detector.captureBaseline(from: text) ? .captured(detector) : .notYet
            }
        }.value
    }

    /// Reads and classifies off the main actor; also returns when the read started. Nil = the read failed.
    private nonisolated static func step(_ reader: any FocusedTextReading, pid: pid_t, detector: CorrectionDetector)
        async -> (StepResult, CorrectionDetector, ContinuousClock.Instant)? {
        await Task.detached(priority: .utility) { () -> (StepResult, CorrectionDetector, ContinuousClock.Instant)? in
            let started = ContinuousClock.now
            switch reader.read(pid: pid) {
            case .unavailable: return nil
            case .secure: return (.secure, detector, started)
            case .text(let text):
                var detector = detector
                let observation = detector.observe(text)
                return (.observed(observation), detector, started)
            }
        }.value
    }
}
