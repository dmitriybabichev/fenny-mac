import Foundation
import Observation

/// State machine for one dictation: AudioRecording → Transcriber → TextCleaner → TextInserting.
///
/// Input events come from the hotkey layer: `pressBegan`/`pressEnded` (hold-to-talk),
/// `toggleLock` (hands-free; the hotkey layer decides when a double-tap happened) and
/// `cancel` (Esc). A press while the previous utterance is still being processed starts the next
/// recording right away; the previous one is transcribed and inserted in the background (in order).
/// Every dictation ends in exactly one `DictationOutcome`, reported through `log` / `onOutcome`.
///
/// Undo for an accidental cancel: Esc during a recording keeps the audio **in memory only** and
/// moves to `.cancelled` (the HUD offers «Вернуть») for `undoOfferDuration`, then `.idle`. The
/// audio itself stays recoverable — `recoverCancelled()` / `pasteLast(lastText:)` — until a new
/// recording starts, `cancel()` is called again, or `recoverableAudioLifetime` passes.
@MainActor @Observable
public final class DictationController {
    public struct Config: Sendable, Equatable {
        /// Recordings shorter than this are accidental taps and are dropped silently.
        public var minimumDuration: TimeInterval = 0.3
        /// If no 100 ms window of the recording reaches this RMS, skip transcription.
        /// 0.005 ≈ -46 dBFS: quiet speech on a low-gain headset still passes; the transcriber has its
        /// own no-speech gate for what slips through.
        public var silenceRMSThreshold: Float = 0.005
        /// Recording stops by itself after this long.
        public var maximumDuration: TimeInterval = 300
        /// How long `.error` stays visible before returning to `.idle`.
        public var errorDisplayDuration: TimeInterval = 3
        /// How long `.cancelled` (the HUD's «Вернуть») stays before returning to `.idle`.
        public var undoOfferDuration: TimeInterval = 4
        /// A cancelled recording's audio is dropped from memory after this long at the latest.
        public var recoverableAudioLifetime: TimeInterval = 120
        /// While recording, how often to check whether an `IncrementalTranscribing` transcriber can start on
        /// the audio so far (a counter read; the audio is copied only when the transcriber asked for it).
        public var prefetchPollInterval: TimeInterval = 0.5
        public init() {}
    }

    public private(set) var state: DictationState = .idle {
        didSet {
            // The countdown belongs to the offer; set before entering `.cancelled`.
            if state != .cancelled { undoCountdown = nil }
            if state != oldValue { onStateChange?(oldValue, state) }
        }
    }
    /// While `.cancelled`: how long «Вернуть» stays offered. Paused while the mouse is over the HUD
    /// (`pauseUndoOffer()` / `resumeUndoOffer()`); the offer never expires while paused. Nil otherwise.
    public private(set) var undoCountdown: UndoCountdown?
    /// Normalized microphone level 0...1 while recording, 0 otherwise.
    public private(set) var audioLevel: Float = 0
    /// Counts level readings (~30/s while recording). Observe this, not `audioLevel`: Observation skips
    /// a set that doesn't change the value, so a run of identical readings (silence below the meter's
    /// floor reads exactly 0) would never reach the UI and the level bars froze on the last word.
    public private(set) var audioLevelReadings = 0

    /// Called once per utterance that produced text (for history): after a successful insertion, after
    /// the clipboard fallback (`record.inserted == false`), and also when the dictation was cancelled
    /// after the paste had already been sent — the text is in the target app, so it belongs in history.
    public var onResult: ((DictationRecord) -> Void)?
    /// Whether the dictation behind the `onResult` being delivered was hands-free at any point.
    public private(set) var resultWasHandsFree = false
    /// Checked right before inserting: is the app that was in front when the dictation started still
    /// in front? If not, the text is not pasted into whatever replaced it; it goes to the clipboard.
    /// Used when `captureTarget` is not set.
    public var isTargetStillFocused: () -> Bool = { true }
    /// A check bound to one dictation's target app.
    public typealias FocusCheck = @MainActor () -> Bool
    /// Called when a recording starts (and for «Вставить последнюю диктовку»): snapshots the app in
    /// front and returns the check for *that* app. Needed because the next dictation may start (and
    /// capture its own target) while this one is still being transcribed.
    public var captureTarget: (() -> FocusCheck)?
    /// Puts the text on the clipboard (plain, persistent) when it could not be inserted.
    public var copyToClipboard: (String) -> Void = { _ in }
    /// Text shown in `.error` after the clipboard fallback (the app localizes it).
    public var fallbackMessage: (DeliveryFallback) -> String = { fallback in
        switch fallback {
        case .targetChanged: "Текст скопирован — вставьте ⌘V"
        case .insertFailed(let error): "\(error.localizedDescription) Текст скопирован — вставьте ⌘V"
        }
    }
    /// One line per dictation event — start, lock, stop and exactly one outcome — for the app log.
    /// Durations, reasons and error codes only; never text.
    public var log: (String) -> Void = { _ in }
    /// Every terminal outcome (also logged).
    public var onOutcome: ((DictationOutcome) -> Void)?

    /// Why the text went to the clipboard instead of the target app.
    public enum DeliveryFallback {
        /// The user switched apps while the speech was being recognized.
        case targetChanged
        /// The inserter threw (secure input, no Accessibility, event posting failed).
        case insertFailed(any Error)
    }
    /// Called synchronously on every state transition (old, new) — unlike observation, no
    /// intermediate state is ever skipped, so sound cues can key off exact transitions.
    public var onStateChange: ((DictationState, DictationState) -> Void)?
    /// Supplies language, vocabulary terms and target app for each utterance (asked when it starts).
    public var contextProvider: () -> DictationContext = { DictationContext() }
    /// Turns a pipeline error into the text shown in `.error` (the app localizes it).
    public var errorMessage: (any Error) -> String = { $0.localizedDescription }
    /// Shown briefly in `.error` when a transcribed recording yields no text (nothing recognized,
    /// or only fillers). nil: the HUD just goes back to idle.
    public var emptyResultMessage: (() -> String)?

    public var transcriber: any Transcriber
    public var cleaner: any TextCleaner
    public let config: Config

    private let recorder: any AudioRecording
    private let inserter: any TextInserting
    private var maxDurationTask: Task<Void, Never>?
    private var errorResetTask: Task<Void, Never>?
    private var undoOfferTask: Task<Void, Never>?
    private var recoverableExpiryTask: Task<Void, Never>?
    /// Hands the recording in progress to an `IncrementalTranscribing` transcriber (transcribe while recording).
    private var prefetchTask: Task<Void, Never>?
    /// Which transcriber holds prefetched work for which dictation, until it is dropped.
    private var prefetchTargets: [Int: any IncrementalTranscribing] = [:]

    /// What a dictation carries from its start to its delivery.
    private struct Job {
        let id: Int
        let context: DictationContext
        let focusCheck: FocusCheck?
        var handsFree: Bool
    }
    /// The recording in progress (nil unless `state` is `.recording`).
    private var recording: Job?
    /// The last cancelled recording, kept in memory for undo. Never persisted, never logged.
    private var recoverable: (job: Job, buffer: AudioBuffer)?
    /// Utterances being transcribed/inserted, by dictation number. They run one after another (each
    /// waits for the previous), so results arrive in the order they were spoken — while the user may
    /// already be recording the next one.
    private var jobs: [Int: Task<Void, Never>] = [:]
    private var jobPhase: [Int: DictationState] = [:]
    private var cancelReasons: [Int: DictationCancelReason] = [:]
    private var lastJob: Task<Void, Never>?
    /// A clipboard-fallback / error message of a background job, shown once nothing else is on screen.
    private var deferredMessage: String?
    /// Per-launch dictation counter for the log (not an identifier of anything).
    private var lastID = 0

    /// A cancelled recording can still be brought back (`recoverCancelled()`).
    public var hasRecoverableAudio: Bool { recoverable != nil }

    /// What `pasteLast(lastText:)` did.
    public enum PasteLastOutcome: Sendable, Equatable {
        /// The cancelled recording is being transcribed and inserted.
        case recovering
        /// The last result is being inserted again.
        case reinserting
        /// Nothing to paste.
        case nothing
        /// A dictation is in progress; nothing was done.
        case busy
    }

    public init(recorder: any AudioRecording,
                transcriber: any Transcriber,
                cleaner: any TextCleaner,
                inserter: any TextInserting,
                config: Config = Config()) {
        self.recorder = recorder
        self.transcriber = transcriber
        self.cleaner = cleaner
        self.inserter = inserter
        self.config = config
        recorder.onLevel = { [weak self] level in
            self?.audioLevel = level
            self?.audioLevelReadings &+= 1
        }
    }

    // MARK: - Events

    /// Trigger down. Starts a recording — also while the previous utterance is still being
    /// transcribed (it finishes in the background); stops a hands-free one.
    public func pressBegan() {
        switch state {
        case .recording(locked: true):
            finishRecording(.stopTap) // tap while locked stops
        case .recording(locked: false):
            break
        case .idle, .error, .cancelled, .transcribing, .cleaning, .inserting:
            startRecording(locked: false)
        }
    }

    public func pressEnded() {
        if state == .recording(locked: false) { finishRecording(.release) }
    }

    public func toggleLock() {
        switch state {
        case .recording(locked: false):
            recording?.handsFree = true
            if let id = recording?.id { log("Dictation #\(id) locked (hands-free)") }
            state = .recording(locked: true)
        case .recording(locked: true):
            finishRecording(.stopTap)
        case .idle, .error, .cancelled, .transcribing, .cleaning, .inserting:
            startRecording(locked: true)
        }
    }

    /// Ends the recording whether or not it is locked (the stop-tap in hands-free mode, the
    /// recorder hitting its length cap, the HUD's stop button). Does nothing unless recording.
    public func stopRecording(reason: DictationStopReason = .other) {
        if case .recording = state { finishRecording(reason) }
    }

    /// Routes a hotkey event through `HotkeyRouter` for the given activation mode.
    public func handle(_ event: HotkeyEvent, mode: DictationMode, cancelReason: DictationCancelReason = .escape) {
        switch HotkeyRouter.command(for: event, mode: mode, state: state) {
        case .pressBegan: pressBegan()
        case .pressEnded: pressEnded()
        case .toggleLock: toggleLock()
        case .stopRecording: stopRecording(reason: .stopTap)
        case .cancel: cancel(reason: cancelReason)
        case .ignore: break
        }
    }

    /// Esc. While recording, the audio is kept in memory for undo (if anything was said) and only the
    /// recording is cancelled — an earlier utterance still being transcribed is delivered. While
    /// processing, the processing is cancelled. In a resting state a kept recording is dropped — a
    /// second cancel means "really discard".
    public func cancel(reason: DictationCancelReason = .escape) {
        switch state {
        case .recording:
            maxDurationTask?.cancel()
            maxDurationTask = nil
            stopPrefetching()
            let buffer = recorder.stop()
            audioLevel = 0
            discardRecoverableAudio()
            guard let job = recording else { settle(); return }
            recording = nil
            // Undo («Вернуть») transcribes the kept audio from scratch; nothing derived from it is kept.
            dropPrefetched(job.id)
            if isWorthTranscribing(buffer) {
                keepForRecovery(job, buffer)
                emit(job.id, .cancelledRecording(reason, keptForUndo: true), audio: buffer.duration)
                undoCountdown = UndoCountdown(duration: config.undoOfferDuration)
                state = .cancelled
                scheduleUndoOfferExpiry()
            } else {
                emit(job.id, .cancelledRecording(reason, keptForUndo: false), audio: buffer.duration)
                settle()
            }
        case .transcribing, .cleaning, .inserting:
            cancelJobs(reason: reason)
            discardRecoverableAudio()
            deferredMessage = nil
            resetToIdle()
        case .error:
            errorResetTask?.cancel()
            discardRecoverableAudio()
            deferredMessage = nil
            settle()
        case .cancelled:
            discardRecoverableAudio()
            settle()
        case .idle:
            discardRecoverableAudio()
        }
    }

    /// Settings changed under the recording, the model is being replaced, the app quits: cancel the
    /// recording *and* everything still being processed.
    public func cancelEverything(reason: DictationCancelReason) {
        if case .recording = state { cancel(reason: reason) }
        cancelJobs(reason: reason)
        switch state {
        case .transcribing, .cleaning, .inserting: resetToIdle()
        default: break
        }
    }

    private func cancelJobs(reason: DictationCancelReason) {
        for (id, task) in jobs {
            cancelReasons[id] = reason
            task.cancel()
        }
        // The tasks log their own outcome when they notice; they no longer own the state.
        jobs.removeAll()
        jobPhase.removeAll()
        lastJob = nil
    }

    // MARK: - Undo / paste last

    /// Transcribes and inserts the cancelled recording (the HUD's «Вернуть», «Вставить последнюю
    /// диктовку»). False when there is nothing kept or a recording is in progress.
    @discardableResult
    public func recoverCancelled() -> Bool {
        guard let kept = recoverable, isResting else { return false }
        // The audio moves into the pipeline; once it is text, "paste last" re-inserts that.
        discardRecoverableAudio()
        errorResetTask?.cancel()
        log("Dictation #\(kept.job.id) recovered (undo)")
        beginProcessing(kept.buffer, job: kept.job)
        return true
    }

    /// Inserts already-recognized text again (no transcription, no `onResult`): for when the paste
    /// landed in the wrong place. Same focus check and clipboard fallback as a dictation.
    @discardableResult
    public func insertAgain(_ text: String) -> Bool {
        guard !text.isEmpty, isResting else { return false }
        errorResetTask?.cancel()
        undoOfferTask?.cancel()
        lastID += 1
        let job = Job(id: lastID, context: DictationContext(), focusCheck: captureTarget?(), handsFree: false)
        log("Dictation #\(job.id) start: paste last again")
        enqueue(job, phase: .inserting) { [weak self] in
            await self?.deliverAgain(text, job: job)
        }
        return true
    }

    /// «Вставить последнюю диктовку»: a cancelled recording still in memory is always the most
    /// recent thing (a new recording drops it), so it wins; otherwise `lastText` is inserted again.
    @discardableResult
    public func pasteLast(lastText: String?) -> PasteLastOutcome {
        guard isResting else { return .busy }
        if recoverCancelled() { return .recovering }
        if let lastText, insertAgain(lastText) { return .reinserting }
        return .nothing
    }

    /// Mouse over the HUD: the «Вернуть» countdown stops until `resumeUndoOffer()`. The hard cap on
    /// keeping the audio (`recoverableAudioLifetime`) still applies.
    public func pauseUndoOffer() {
        guard state == .cancelled, var countdown = undoCountdown, !countdown.isPaused else { return }
        countdown.pause()
        undoCountdown = countdown
        undoOfferTask?.cancel()
        undoOfferTask = nil
    }

    /// Mouse left the HUD: the countdown continues from where it paused.
    public func resumeUndoOffer() {
        guard state == .cancelled, var countdown = undoCountdown, countdown.isPaused else { return }
        countdown.resume()
        undoCountdown = countdown
        scheduleUndoOfferExpiry()
    }

    private func scheduleUndoOfferExpiry() {
        undoOfferTask?.cancel()
        undoOfferTask = nil
        guard let countdown = undoCountdown, !countdown.isPaused else { return }
        let delay = countdown.remaining()
        undoOfferTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.state == .cancelled,
                  self.undoCountdown?.isPaused == false else { return }
            self.settle()
        }
    }

    /// Drops the kept audio of a cancelled recording (if any).
    public func discardRecoverableAudio() {
        recoverable = nil
        recoverableExpiryTask?.cancel()
        recoverableExpiryTask = nil
        undoOfferTask?.cancel()
        undoOfferTask = nil
    }

    /// Nothing on screen that a paste-last / undo would interrupt (background processing may run).
    private var isResting: Bool {
        switch state {
        case .idle, .error, .cancelled: true
        case .recording, .transcribing, .cleaning, .inserting: false
        }
    }

    private func keepForRecovery(_ job: Job, _ buffer: AudioBuffer) {
        recoverable = (job, buffer)
        let lifetime = config.recoverableAudioLifetime
        recoverableExpiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(lifetime))
            guard !Task.isCancelled, let self else { return }
            self.recoverable = nil
            self.recoverableExpiryTask = nil
            if self.state == .cancelled { self.settle() }
        }
    }

    private func deliverAgain(_ text: String, job: Job) async {
        if Task.isCancelled {
            finishJob(job.id, .cancelledProcessing(cancelReasons[job.id] ?? .other, pasteSent: false))
            return
        }
        let focused = job.focusCheck ?? isTargetStillFocused
        guard focused() else {
            copyToClipboard(text)
            finishJob(job.id, .clipboard(reason: "targetChanged"), message: { $0.fallbackMessage(.targetChanged) })
            return
        }
        do {
            try await inserter.insert(text)
        } catch is CancellationError {
            finishJob(job.id, .cancelledProcessing(cancelReasons[job.id] ?? .other, pasteSent: true))
            return
        } catch {
            copyToClipboard(text)
            finishJob(job.id, .clipboard(reason: "insertFailed.\(ErrorCode.code(for: error))"),
                      message: { $0.fallbackMessage(.insertFailed(error)) })
            return
        }
        finishJob(job.id, .inserted)
    }

    // MARK: - Recording

    private func startRecording(locked: Bool) {
        errorResetTask?.cancel()
        // A new recording replaces whatever cancelled one was kept for undo.
        discardRecoverableAudio()
        let busy = jobs.keys.max()
        do {
            try recorder.start()
        } catch {
            let code = ErrorCode.code(for: error)
            log("Dictation start failed: \(code)")
            onOutcome?(.failed(code: code))
            fail(error)
            return
        }
        lastID += 1
        let job = Job(id: lastID, context: contextProvider(), focusCheck: captureTarget?(), handsFree: locked)
        recording = job
        log("Dictation #\(job.id) start: \(locked ? "hands-free" : "hold")\(busy.map { " (#\($0) still processing)" } ?? "")")
        state = .recording(locked: locked)
        startPrefetching(job)
        let maxDuration = config.maximumDuration
        maxDurationTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(maxDuration))
            guard !Task.isCancelled, let self, case .recording = self.state else { return }
            self.finishRecording(.lengthCap)
        }
    }

    private func finishRecording(_ reason: DictationStopReason) {
        maxDurationTask?.cancel()
        maxDurationTask = nil
        stopPrefetching()
        let buffer = recorder.stop()
        audioLevel = 0
        guard let job = recording else { settle(); return }
        recording = nil
        log(String(format: "Dictation #%d stop: %@, audio %.1fs", job.id, reason.rawValue, buffer.duration))
        // Long enough and not silent: accidental taps and silence are dropped (and logged).
        if buffer.duration < config.minimumDuration {
            dropPrefetched(job.id)
            emit(job.id, .tooShort, audio: buffer.duration)
            settle()
            return
        }
        let peak = Self.maxWindowRMS(buffer)
        if peak < config.silenceRMSThreshold {
            dropPrefetched(job.id)
            emit(job.id, .silent, audio: buffer.duration, notes: [String(format: "peak %.0f dBFS", Self.dBFS(peak))])
            settle()
            return
        }
        beginProcessing(buffer, job: job)
    }

    // MARK: - Transcribe while recording

    /// Polls the recorder while `job` is being recorded and hands the audio so far to the transcriber
    /// whenever it says it can do more with it (`IncrementalTranscribing`); otherwise does nothing.
    private func startPrefetching(_ job: Job) {
        stopPrefetching()
        guard let source = recorder as? AudioSnapshotting,
              let target = transcriber as? IncrementalTranscribing else { return }
        prefetchTargets[job.id] = target
        let interval = config.prefetchPollInterval
        let context = job.context
        prefetchTask = Task { [weak self] in
            var needed = 1
            while true {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self, self.recording?.id == job.id else { return }
                guard source.capturedSampleCount >= needed else { continue }
                let audio = source.snapshot()
                guard let next = await target.prefetch(audio, context: context, session: job.id) else { return }
                needed = max(next, audio.samples.count + 1)
            }
        }
    }

    private func stopPrefetching() {
        prefetchTask?.cancel()
        prefetchTask = nil
    }

    /// Drops what was prefetched for dictation `id` (memory only; also stops its pending work).
    private func dropPrefetched(_ id: Int) {
        guard let target = prefetchTargets.removeValue(forKey: id) else { return }
        Task { await target.discardPrefetch(session: id) }
    }

    private func isWorthTranscribing(_ buffer: AudioBuffer) -> Bool {
        buffer.duration >= config.minimumDuration && Self.maxWindowRMS(buffer) >= config.silenceRMSThreshold
    }

    private func beginProcessing(_ buffer: AudioBuffer, job: Job) {
        undoOfferTask?.cancel()
        enqueue(job, phase: .transcribing) { [weak self] in
            await self?.process(buffer, job: job)
        }
    }

    /// Runs `work` after every job queued before it, and shows `phase` (the newest job is the one the
    /// HUD follows; an older one finishing in the background never touches the state).
    private func enqueue(_ job: Job, phase: DictationState, _ work: @escaping @MainActor () async -> Void) {
        jobPhase[job.id] = phase
        state = phase
        let previous = lastJob
        let task = Task { @MainActor in
            await previous?.value
            await work()
        }
        jobs[job.id] = task
        lastJob = task
    }

    /// Moves the HUD along for job `id` — only if it is the newest job and nothing else (a new
    /// recording, the undo offer, an error) is on screen.
    private func setPhase(_ id: Int, _ phase: DictationState) {
        guard jobs[id] != nil else { return }
        jobPhase[id] = phase
        guard id == jobs.keys.max(), isProcessingState(state) else { return }
        state = phase
    }

    private func process(_ buffer: AudioBuffer, job: Job) async {
        let id = job.id
        // Whatever was prefetched for this recording has been used by `transcribe` (or never will be).
        defer { dropPrefetched(id) }
        let context = job.context
        let clock = ContinuousClock()
        var notes: [String] = []
        var asrTime: TimeInterval?
        do {
            try Task.checkCancellation()
            let t0 = clock.now
            let transcription = try await transcriber.transcribe(buffer, context: context)
            try Task.checkCancellation()
            let transcriptionDuration = clock.now - t0
            asrTime = transcriptionDuration.seconds
            notes = transcription.notes
            let raw = transcription.text.trimmed
            guard !raw.isEmpty else {
                finishJob(id, .emptyTranscription, audio: buffer.duration, asr: asrTime, notes: notes,
                          notice: emptyResultMessage)
                return
            }

            setPhase(id, .cleaning)
            let t1 = clock.now
            let cleaned: String
            var path: String?
            if let pipeline = cleaner as? CleaningPipeline {
                let result = await pipeline.cleanDetailed(raw, context: context)
                cleaned = result.text
                path = result.pathLabel
            } else {
                cleaned = try await cleaner.clean(raw, context: context)
            }
            try Task.checkCancellation()
            let cleaningDuration = clock.now - t1
            guard !cleaned.isEmpty else {
                finishJob(id, .emptyAfterCleaning, audio: buffer.duration, asr: asrTime, notes: notes,
                          notice: emptyResultMessage)
                return
            }

            setPhase(id, .inserting)
            let t2 = clock.now
            func record(inserted: Bool) -> DictationRecord {
                DictationRecord(
                    rawText: raw, cleanedText: cleaned, targetAppBundleID: context.targetAppBundleID,
                    audioDuration: buffer.duration,
                    transcriptionDuration: transcriptionDuration.seconds,
                    cleaningDuration: cleaningDuration.seconds,
                    insertionDuration: (clock.now - t2).seconds,
                    cleaningPath: path, inserted: inserted,
                    detectedLanguage: transcription.detectedLanguage)
            }
            func report(_ record: DictationRecord) {
                resultWasHandsFree = job.handsFree
                onResult?(record)
            }
            var details = notes
            details.insert(String(format: "clean %.3fs (%@)", cleaningDuration.seconds, path ?? "-"), at: 0)
            if let lang = transcription.detectedLanguage { details.insert("lang \(lang)", at: 0) }

            let focused = job.focusCheck ?? isTargetStillFocused
            guard focused() else {
                // The text could not go into the target app: leave it on the clipboard, keep it in
                // history and tell the user how to paste it.
                copyToClipboard(cleaned)
                report(record(inserted: false))
                finishJob(id, .clipboard(reason: "targetChanged"), audio: buffer.duration, asr: asrTime,
                          notes: details, message: { $0.fallbackMessage(.targetChanged) })
                return
            }
            do {
                try await inserter.insert(cleaned)
            } catch is CancellationError {
                // Cancelled mid-insert (settings change, quit): ⌘V may already be out, so keep the record.
                report(record(inserted: true))
                finishJob(id, .cancelledProcessing(cancelReasons[id] ?? .other, pasteSent: true),
                          audio: buffer.duration, asr: asrTime, notes: details)
                return
            } catch {
                // Even if the dictation was cancelled meanwhile, the text must not vanish.
                copyToClipboard(cleaned)
                report(record(inserted: false))
                finishJob(id, .clipboard(reason: "insertFailed.\(ErrorCode.code(for: error))"),
                          audio: buffer.duration, asr: asrTime, notes: details,
                          message: { $0.fallbackMessage(.insertFailed(error)) })
                return
            }
            // Past this point the text is in the target app: never drop the record, even if the
            // dictation was cancelled meanwhile — but then cancel() already owns the state.
            report(record(inserted: true))
            details.append(String(format: "insert %.2fs", (clock.now - t2).seconds))
            finishJob(id, .inserted, audio: buffer.duration, asr: asrTime, notes: details)
        } catch is CancellationError {
            finishJob(id, .cancelledProcessing(cancelReasons[id] ?? .other, pasteSent: false),
                      audio: buffer.duration, asr: asrTime, notes: notes)
        } catch {
            finishJob(id, .failed(code: ErrorCode.code(for: error)), audio: buffer.duration, asr: asrTime,
                      notes: notes, message: { $0.errorMessage(error) })
        }
    }

    /// Logs the job's outcome and, if it still owns the screen, moves the state on. `message` is only
    /// evaluated when it will be shown (the app's closures record telemetry). `notice` is a passing
    /// remark (nothing recognized): shown only if nothing else is going on, never deferred.
    private func finishJob(_ id: Int, _ outcome: DictationOutcome, audio: TimeInterval? = nil,
                           asr: TimeInterval? = nil, notes: [String] = [],
                           message: ((DictationController) -> String)? = nil,
                           notice: (() -> String)? = nil) {
        let live = jobs.removeValue(forKey: id) != nil
        jobPhase[id] = nil
        cancelReasons[id] = nil
        emit(id, outcome, audio: audio, asr: asr, notes: notes)
        guard live else { return } // cancelled: cancel() already moved the state on
        if let notice, recording == nil, isProcessingState(state), jobs.isEmpty, deferredMessage == nil {
            showError(notice())
            return
        }
        if let message {
            let text = message(self)
            if recording == nil, isProcessingState(state), jobs.isEmpty {
                showError(text)
            } else {
                deferredMessage = text
                if recording == nil, isProcessingState(state) { settle() }
            }
            return
        }
        if recording == nil, isProcessingState(state) { settle() }
    }

    private func emit(_ id: Int, _ outcome: DictationOutcome, audio: TimeInterval? = nil,
                      asr: TimeInterval? = nil, notes: [String] = []) {
        var parts = ["Dictation #\(id) end: \(outcome.label)"]
        if let audio { parts.append(String(format: "audio %.1fs", audio)) }
        if let asr { parts.append(String(format: "asr %.2fs", asr)) }
        parts.append(contentsOf: notes)
        log(parts.joined(separator: " · "))
        onOutcome?(outcome)
    }

    /// Nothing left to show for the finished work: the newest job still running, a deferred message,
    /// or idle.
    private func settle() {
        if let newest = jobs.keys.max() {
            state = jobPhase[newest] ?? .transcribing
        } else if let message = deferredMessage {
            deferredMessage = nil
            showError(message)
        } else {
            state = .idle
        }
    }

    private func isProcessingState(_ state: DictationState) -> Bool {
        switch state {
        case .transcribing, .cleaning, .inserting: true
        default: false
        }
    }

    private func fail(_ error: Error) {
        showError(errorMessage(error))
    }

    private func showError(_ message: String) {
        errorResetTask?.cancel()
        state = .error(message)
        let delay = config.errorDisplayDuration
        errorResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, case .error = self.state else { return }
            self.settle()
        }
    }

    private func resetToIdle() {
        audioLevel = 0
        state = .idle
    }

    static func dBFS(_ rms: Float) -> Float { rms > 0 ? 20 * log10(rms) : -120 }

    /// Highest RMS over 100 ms windows — a cheap "was anything said" detector.
    static func maxWindowRMS(_ buffer: AudioBuffer) -> Float {
        let window = Int(AudioBuffer.sampleRate / 10)
        guard !buffer.samples.isEmpty else { return 0 }
        var best: Float = 0
        var start = 0
        while start < buffer.samples.count {
            let end = min(start + window, buffer.samples.count)
            var sum: Float = 0
            for i in start..<end { sum += buffer.samples[i] * buffer.samples[i] }
            best = max(best, (sum / Float(end - start)).squareRoot())
            start = end
        }
        return best
    }
}

extension Duration {
    var seconds: TimeInterval {
        let (s, attos) = components
        return TimeInterval(s) + TimeInterval(attos) / 1e18
    }
}
