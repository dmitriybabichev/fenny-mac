import AppKit
import Foundation
import Observation
import ServiceManagement
import FennyAudio
import FennyWhisperMLX
import FennyCore
import FennySystem

/// Wires the real modules to the view model:
/// hotkey → DictationController(AudioRecorder → MLX Whisper → RuleCleaner → TextInserter) → history.
/// v1: no LLM cleanup — the "Приводить текст в порядок" toggle switches rule cleanup.
@MainActor
final class RealBackend: FennyBackend {
    private weak var model: AppViewModel?

    private let recorder = AudioRecorder(configuration: .init(maxDuration: 300))
    private let inserter = TextInserter()
    /// `-FennyModelsRoot /some/dir` (QA builds only) points the manager at another folder, e.g. an empty
    /// one to exercise the "no model installed" path without touching the real downloads.
    private let asrManager: MLXWhisperModelManager = {
        #if FENNY_QA
        if let root = LaunchArguments.string("FennyModelsRoot") {
            return MLXWhisperModelManager(rootDirectory: URL(fileURLWithPath: root, isDirectory: true))
        }
        #endif
        return MLXWhisperModelManager()
    }()
    private let vocabularyStore = VocabularyStore()
    /// Opened with the longest window so nothing the user may still want is pruned before
    /// `attach` applies their actual retention.
    private let historyStore = HistoryStore(retention: .thirtyDays)
    private let sounds = SoundCues(isEnabled: false, volume: 0.15)
    private var transcriber: MLXWhisperTranscriber
    private var controller: DictationController
    private var hotkey: HotkeyMonitor?
    private var downloads: [String: Task<Void, Never>] = [:]
    private var permissionTimer: Timer?
    private var maintenanceTimer: Timer?
    private var targetApp: FrontmostApp?
    private var recorderPrepared = false
    /// Tells when a microphone appears or disappears or macOS switches its input (headphones connect).
    private var deviceObserver: AudioDeviceObserver?
    private var microphoneRefresh: Task<Void, Never>?
    /// The microphone the recorder is set to; nil until the first look at the devices.
    private var microphone: MicrophoneChoice.Resolution?
    /// What `microphone` was decided on: the setting and the lid.
    private var microphoneSetting: MicrophoneSetting = .mac
    private var microphoneReset: Task<Void, Never>?
    private var microphoneLidClosed = false
    /// The devices changed during a recording; it keeps its microphone, the choice is redone when it ends.
    private var microphoneChangePending = false
    /// ⌃⌥V «Вставить последнюю диктовку» (registered while the setting is on).
    private let pasteLastShortcut = GlobalShortcut(.controlOptionV)
    /// The last app in front other than Fenny: where the menu's «Вставить последнюю диктовку» pastes
    /// (opening the menu can bring Fenny forward). Process id only, in memory.
    private var lastExternalApp: FrontmostApp?
    private var activationObserver: NSObjectProtocol?
    /// The last result's text, in memory, for «Вставить последнюю диктовку». With history off it is
    /// forgotten after `lastResultLifetimeWithoutHistory`; with history on it is the history's first row anyway.
    private var lastResult: (id: UUID, text: String, date: Date)?
    private static let lastResultLifetimeWithoutHistory: TimeInterval = 120
    /// Learn from corrections: after an inserted dictation, watches the field for a hand-fixed word
    /// (field text in memory only, never logged).
    private let correctionWatcher = CorrectionWatcher()
    /// Dictations started so far in this run (each recording and «paste again»), counted when the
    /// controller snapshots the target.
    private var dictationsStarted = 0
    /// The dictation being delivered right now (its start number and target, pid + bundle id, in memory),
    /// stamped by its focus check just before the paste. Jobs insert one at a time, so in `didFinish` this
    /// is the finished record's own: the watch goes to the app it was pasted into, and only if no newer
    /// dictation started meanwhile.
    private var delivering: (number: Int, target: FrontmostApp?)?
    /// Pairs the user took back with «Отменить» in this run: never learned again (never persisted).
    private var undoneCorrections: [CorrectionCandidate] = []
    private static let undoneCorrectionsCap = 50
    /// How long «Отменить» stays after a word was learned (paused while hovered).
    private static let learnedNoticeSeconds: TimeInterval = 8

    /// Fenny ships one speech model; there is nothing to choose. The default is the 8-bit turbo
    /// checkpoint. A Mac that still has only the fp16 checkpoint of earlier builds keeps using it (the
    /// transcriber quantizes it in memory to the same 8-bit layout, so memory is the same); once that
    /// file is deleted, the default takes over and is offered for download.
    private var asrModelID: String { Self.resolveModelID(asrManager) }

    static func resolveModelID(_ manager: MLXWhisperModelManager) -> String {
        let preferred = MLXWhisperModelManager.defaultModelID
        let legacy = MLXWhisperModelManager.legacyFP16ModelID
        if !manager.isInstalled(preferred), manager.isInstalled(legacy) { return legacy }
        return preferred
    }

    init() {
        let initialModelID = Self.resolveModelID(asrManager)
        transcriberModelID = initialModelID
        transcriber = MLXWhisperTranscriber(options: Self.transcriberOptions(modelID: initialModelID), manager: asrManager)
        controller = DictationController(
            recorder: recorder,
            transcriber: transcriber,
            cleaner: RuleCleaner(),
            inserter: inserter
        )
    }

    private static func transcriberOptions(modelID: String) -> MLXWhisperTranscriber.Options {
        var options = MLXWhisperTranscriber.Options()
        options.modelID = modelID
        if modelID == MLXWhisperModelManager.legacyFP16ModelID {
            // Same weights the 8-bit checkpoint carries, produced at load time (≈ +0.1 s).
            options.quantizeOnLoad = WhisperModel.LoadTimeQuantization(scope: .all, bits: 8)
        }
        return options
    }

    /// Checkpoint the current `transcriber` was built for (its `options` live on the actor).
    private var transcriberModelID: String

    private func makeTranscriber(modelID: String) -> MLXWhisperTranscriber {
        transcriberModelID = modelID
        return MLXWhisperTranscriber(options: Self.transcriberOptions(modelID: modelID), manager: asrManager)
    }

    // MARK: - Attach

    func attach(to model: AppViewModel) {
        self.model = model
        model.vocabulary = vocabularyStore.userVocabulary.entries.map {
            VocabularyRow(id: $0.id, canonical: $0.canonical, spokenForms: $0.aliases)
        }
        historyStore.retention = model.settings.historyRetention
        model.history = historyStore.records.map(Self.row)

        controller.contextProvider = { [weak self] in
            guard let self, let model = self.model else { return DictationContext() }
            return DictationContext(
                language: model.settings.language,
                languages: model.settings.languages,
                vocabulary: self.vocabularyStore.effectiveVocabulary.terms,
                targetAppBundleID: self.targetApp?.bundleID
            )
        }
        controller.onResult = { [weak self] record in self?.didFinish(record) }
        // One line per start/stop/outcome of every dictation (no text) — see DictationOutcome.
        controller.log = { FennyLog.shared.info($0) }
        controller.errorMessage = { error in
            TelemetryService.shared.recordError(ErrorCode.code(for: error))
            return UserFacingText.message(for: error)
        }
        // Paste only into the app the dictation started in. Fenny's own windows (settings, the
        // onboarding practice field) count too when they were in front at press time. Snapshotted per
        // dictation: the next one may start (and set `targetApp`) while this one is still transcribing.
        controller.captureTarget = { [weak self] in
            let target = self?.targetApp
            self?.dictationsStarted += 1
            let number = self?.dictationsStarted ?? 0
            return { [weak self] in
                self?.delivering = (number, target)
                guard let target else { return FrontmostApp.current() == nil }
                return target.isStillFrontmost
            }
        }
        controller.copyToClipboard = { text in
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
        controller.fallbackMessage = { reason in
            let code: String = switch reason {
            case .targetChanged: "insert.targetChanged"
            case .insertFailed(let error): "insert.failed.\(ErrorCode.code(for: error))"
            }
            TelemetryService.shared.recordError(code)
            return switch reason {
            case .targetChanged: String(localized: "Текст скопирован — вставьте ⌘V")
            case .insertFailed: String(localized: "Не удалось вставить — нажмите ⌘V")
            }
        }
        // A recording that yields no text says so instead of the HUD just vanishing.
        controller.emptyResultMessage = { String(localized: "Не удалось распознать речь") }
        controller.onStateChange = { [weak self] old, new in self?.controllerDidChangeState(from: old, to: new) }
        // The recorder stops capturing at its cap; end the dictation (locked or not) so the audio is used.
        recorder.onLimitReached = { [weak self] in self?.controller.stopRecording(reason: .lengthCap) }
        recorder.onBands = { [weak self] bands in self?.bandsDidUpdate(bands) }
        model.captureReport = { [weak self] in self?.recorder.captureSummary ?? "?" }
        // The recorder starts the microphone in the background; when nothing could be captured at all
        // (no microphone, or it would not start), end the empty recording and say so.
        recorder.onCaptureFailed = { [weak self] error in
            guard let self, self.recorder.isRecording else { return }
            FennyLog.shared.info("Dictation ended: microphone failed (\(ErrorCode.code(for: error)))")
            self.controller.cancel(reason: .other)
            self.flash(UserFacingText.message(for: error))
        }

        pasteLastShortcut.onPress = { [weak self] in self?.pasteLastDictation(fromMenu: false) }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ownPID else { return }
            let snapshot = FrontmostApp(bundleID: app.bundleIdentifier, name: nil, processID: app.processIdentifier)
            MainActor.assumeIsolated { self?.lastExternalApp = snapshot }
        }
        if let front = FrontmostApp.current(), front.processID != ownPID { lastExternalApp = front }
        observeSystemEvents()
        // Before the recorder builds its engine (as soon as the microphone is allowed), so it is built once.
        microphoneSetting = model.settings.microphone
        applyMicrophones(AudioInputDevices.list(), lidClosed: MicrophoneChoice.isLidClosed())
        deviceObserver = AudioDeviceObserver { [weak self] in self?.refreshMicrophones() }

        applySettings(model.settings)
        refreshModels()
        refreshPermissions()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPermissions() }
        }
        // Expired history and the idle model are checked once a minute; both checks are trivial.
        maintenanceTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.runMaintenance() }
        }
        maintenanceTimer?.tolerance = 15
        prepareTranscriberIfInstalled()
    }

    /// Sleep and screen lock are logged with the dictation state (a recording that "stopped by
    /// itself" around one of them leaves a line). Going to sleep mid-recording stops it, so what was
    /// said so far is transcribed instead of hanging on a dead audio engine.
    private func observeSystemEvents() {
        let center = NSWorkspace.shared.notificationCenter
        systemObservers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                FennyLog.shared.info("System: going to sleep (dictation \(Self.stateLabel(self.controller.state)))")
                self.controller.stopRecording(reason: .systemSleep)
            }
        })
        systemObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            FennyLog.shared.info("System: woke up")
            // The lid may have been opened or closed, headphones gone.
            MainActor.assumeIsolated { self?.refreshMicrophones() }
        })
        let distributed = DistributedNotificationCenter.default()
        for (name, label) in [("com.apple.screenIsLocked", "screen locked"), ("com.apple.screenIsUnlocked", "screen unlocked")] {
            systemObservers.append(distributed.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    FennyLog.shared.info("System: \(label) (dictation \(Self.stateLabel(self.controller.state)))")
                }
            })
        }
    }

    private var systemObservers: [NSObjectProtocol] = []

    /// State without the error message (it may carry a localized description).
    private static func stateLabel(_ state: DictationState) -> String {
        switch state {
        case .idle: "idle"
        case .recording(let locked): locked ? "recording hands-free" : "recording"
        case .transcribing: "transcribing"
        case .cleaning: "cleaning"
        case .inserting: "inserting"
        case .error: "error"
        case .cancelled: "cancelled"
        }
    }

    private func runMaintenance() {
        pruneHistory()
        _ = currentLastText // with history off, forgets the last text once it is too old
        unloadModelIfIdle()
    }

    private func pruneHistory() {
        guard historyStore.prune(), let model else { return }
        model.history = historyStore.records.map(Self.row)
    }

    // MARK: - Dictation

    /// The indicator's level ribbon. Its value is the voice: the mean of the speech bands (SpectrumAnalysis,
    /// 120 Hz – 4.5 kHz, noise-gated) — the harshest sibilants, breath and key clicks don't spike it the way the
    /// raw RMS did. Readings come ~30×/s with the recorder's level tick; the ribbon steps at a calm 12/s, each
    /// step the mean of its readings, then smoothed: quick rise, a slightly softer fall, so syllables and the gaps between
    /// words show. (Peak-per-step ×1.3 with a slow fall sat at the top 40 % of the time in steady speech.)
    private static let levelStep: TimeInterval = 1.0 / 12
    private static let levelAttack: Float = 0.7
    private static let levelRelease: Float = 0.55
    private var levelSum: Float = 0
    private var levelCount = 0
    private var levelShown: Float = 0
    private var lastLevelStep = Date.distantPast

    private func bandsDidUpdate(_ bands: [Float]) {
        guard let model, case .recording = controller.state, !bands.isEmpty else { return }
        levelSum += bands.reduce(0, +) / Float(bands.count)
        levelCount += 1
        let now = Date()
        guard now.timeIntervalSince(lastLevelStep) >= Self.levelStep else { return }
        let step = levelSum / Float(max(1, levelCount))
        levelShown += (step - levelShown) * (step > levelShown ? Self.levelAttack : Self.levelRelease)
        if step == 0, levelShown < 0.01 { levelShown = 0 }
        // Every step, silence too: the ribbon keeps moving (a repeated 0 never stalls it).
        model.audioLevel = levelShown
        levelSum = 0
        levelCount = 0
        lastLevelStep = now
    }

    private func controllerDidChangeState(from old: DictationState, to new: DictationState) {
        switch (old, new) {
        case (.recording, .recording): break
        case (_, .recording): sounds.play(.start)
        case (.recording, .transcribing): sounds.play(.stop)
        case (.recording, .idle), (.recording, .cancelled): sounds.play(.cancel)
        default: break
        }
        model?.undoCountdown = controller.undoCountdown
        model?.dictationState = new
        if case .recording = new {} else {
            model?.audioLevel = 0
            // The next recording starts from silence, not from the tail of this one.
            levelSum = 0
            levelCount = 0
            levelShown = 0
        }

        // Recording ended without a key event (length cap / auto-stop): the decider still believes
        // the session is live and would treat the next press as its "stop". Drop it.
        if Self.isRecording(old), !Self.isRecording(new), let hotkey, hotkey.decider.isRecording {
            hotkey.resetSession()
        }
        if Self.isRecording(old), !Self.isRecording(new), microphoneChangePending { refreshMicrophones() }
    }

    // MARK: - Microphone

    /// Looks at the microphones again and sets the recorder to the right one. The devices are read off
    /// the main thread (CoreAudio can take its time while a headset is connecting), a moment later: a
    /// connecting headset reports several changes in a row.
    private func refreshMicrophones() {
        microphoneRefresh?.cancel()
        microphoneRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let (devices, lidClosed) = await Task.detached {
                (AudioInputDevices.list(), MicrophoneChoice.isLidClosed())
            }.value
            guard !Task.isCancelled else { return }
            self?.applyMicrophones(devices, lidClosed: lidClosed)
        }
    }

    /// Which microphone to record from (`MicrophoneChoice`: the Mac's own even with Bluetooth headphones
    /// connected, unless the setting is off). Rebinds the recorder's input unit only when the answer
    /// changed. Logged by kind only — never a device name or id.
    private func applyMicrophones(_ devices: [AudioInputDevice], lidClosed: Bool) {
        guard let model else { return }
        // For the picker: everything but the Mac's own microphone (that one is the first choice there).
        let listed = devices.filter { $0.transport != .builtIn }
            .map { MicrophoneOption(uid: $0.uid, name: $0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if model.microphones != listed { model.microphones = listed }
        resetPickedMicrophoneIfGone(devices)
        guard !recorder.isRecording else {
            microphoneChangePending = true
            return
        }
        microphoneChangePending = false
        microphoneLidClosed = lidClosed
        let resolution = MicrophoneChoice.resolve(model.settings.microphone.preference, devices: devices, lidClosed: lidClosed)
        guard resolution != microphone else { return }
        let systemInput = devices.first(where: \.isDefault)?.transport.rawValue ?? "none"
        do {
            try recorder.selectInputDevice(resolution.deviceID)
            microphone = resolution
            FennyLog.shared.info("Microphone: \(resolution.source.rawValue) (system input: \(systemInput))")
        } catch {
            FennyLog.shared.error("Microphone: \(resolution.source.rawValue) not usable (\(ErrorCode.code(for: error))), following the system input")
            try? recorder.selectInputDevice(nil)
            microphone = MicrophoneChoice.Resolution(deviceID: nil, source: .systemDefault)
        }
    }

    /// A microphone picked by hand and then disconnected: the setting goes back to «Микрофон Mac». After a short
    /// wait, because a Bluetooth headset drops out of the device list for a moment while it switches modes.
    private func resetPickedMicrophoneIfGone(_ devices: [AudioInputDevice]) {
        guard let model, MicrophoneChoice.isMissing(model.settings.microphone.preference, devices: devices) else {
            microphoneReset?.cancel()
            microphoneReset = nil
            return
        }
        guard microphoneReset == nil else { return }
        let picked = model.settings.microphone
        microphoneReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            let devices = await Task.detached { AudioInputDevices.list() }.value
            guard !Task.isCancelled, let self, let model = self.model else { return }
            self.microphoneReset = nil
            guard model.settings.microphone == picked,
                  MicrophoneChoice.isMissing(picked.preference, devices: devices) else { return }
            FennyLog.shared.info("Microphone: the picked one is gone, back to the Mac's")
            model.settings.microphone = .mac
        }
    }

    private static func isRecording(_ state: DictationState) -> Bool {
        if case .recording = state { return true }
        return false
    }

    private func handle(_ action: HotkeyAction) {
        guard let model else { return }
        let event: HotkeyEvent
        switch action {
        case .pressBegan: event = .pressBegan
        case .pressEnded: event = .pressEnded
        case .doubleTap: event = .doubleTap
        case .cancel, .chordCancelled: event = .cancel
        case .chordIgnored:
            // Never which key: only that one went down while the trigger was held.
            FennyLog.shared.info("Hotkey: another key while the trigger is held — recording kept")
            return
        }
        let cancelReason: DictationCancelReason = action == .chordCancelled ? .otherKey : .escape
        let mode = model.settings.dictationMode
        if event == .cancel {
            switch controller.state {
            case .idle, .error, .cancelled: break
            default: TelemetryService.shared.recordCancel()
            }
        }
        if HotkeyRouter.startsRecording(event, mode: mode, state: controller.state) {
            guard canStartDictation() else {
                // The decider already counts this press as a session; forget it so the next press
                // (after the permission/model is sorted) starts cleanly instead of being swallowed.
                hotkey?.resetSession()
                return
            }
            // A new dictation ends the watch for the previous one's correction.
            correctionWatcher.cancel()
            // Captured at press time: this is the app the text belongs to (history, per-app styles)
            // and the only app it may be pasted into.
            targetApp = FrontmostApp.current()
            reloadModelIfUnloaded()
        }
        controller.handle(event, mode: mode, cancelReason: cancelReason)
        // The controller ignores presses while it is busy; the decider must not keep a session the
        // controller never started (a double tap while transcribing would swallow the next press).
        hotkey?.syncSession(appIsRecording: Self.isRecording(controller.state))
    }

    /// Explains in the HUD why dictation can't start instead of silently recording audio that
    /// could never be transcribed.
    private func canStartDictation() -> Bool {
        guard let model else { return false }
        if Permissions.microphoneStatus() != .granted {
            FennyLog.shared.info("Dictation start refused: microphone")
            if Permissions.microphoneStatus() == .notDetermined {
                Task { _ = await Permissions.requestMicrophone(); self.refreshPermissions() }
            }
            flash(String(localized: "Нужен доступ к микрофону"))
            return false
        }
        // Same check the inserter makes — but here, before the user talks for nothing.
        if !Permissions.canPostEvents() {
            FennyLog.shared.info("Dictation start refused: accessibility")
            flash(String(localized: "Включите «Универсальный доступ»"))
            return false
        }
        // A routine load (app launch, ~1 s) must not refuse the press: record now — the transcriber
        // joins the in-flight `prepare()` when the recording ends. Only the first-time preparation
        // (checksums, minutes) still blocks.
        if model.asrReadiness == .preparing(firstTime: false) {
            FennyLog.shared.info("Dictation start while the model is loading — transcription will wait for it")
        } else if let message = model.asrReadiness.blockingMessage {
            FennyLog.shared.info("Dictation start refused: model \(model.asrReadiness.logLabel)")
            flash(message)
            if case .failed = model.asrReadiness { prepareTranscriberIfInstalled() } // retry on demand
            return false
        }
        // Closing or opening the lid is not always reported as a device change; the built-in microphone
        // is off under a closed lid, so look again before recording from it.
        if MicrophoneChoice.isLidClosed() != microphoneLidClosed {
            applyMicrophones(AudioInputDevices.list(), lidClosed: !microphoneLidClosed)
        }
        prepareRecorderIfNeeded()
        return true
    }

    /// Binds the recorder's input unit once (in the background; no capture, no mic indicator) so `start()` only has to
    /// start it. Called as soon as the mic is granted, so the first dictation is not clipped.
    private func prepareRecorderIfNeeded() {
        guard !recorderPrepared else { return }
        recorderPrepared = true
        do {
            try recorder.prepare()
        } catch {
            recorderPrepared = false
            FennyLog.shared.error("Recorder prepare failed: \(ErrorCode.code(for: error))")
        }
    }

    /// A one-line HUD message; it stays while hovered.
    private func flash(_ message: String, seconds: Double = 2.5) {
        guard let model else { return }
        // Never cover a dictation in progress (e.g. a background download failing mid-recording).
        switch controller.state {
        case .idle, .error, .cancelled: break
        default: return
        }
        model.dictationState = .error(message)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            while let model = self?.model, model.hudNoticeHovered, case .error(message) = model.dictationState {
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard let self, let model = self.model, case .error(message) = model.dictationState else { return }
            model.dictationState = self.controller.state
        }
    }

    func performHUDNoticeAction(_ action: HUDNoticeAction) {
        dismissHUDNotice()
        switch action {
        case .undoLearnedWord(let learned): undoLearnedWord(learned)
        }
    }

    func dismissHUDNotice() {
        if let model, case .error = model.dictationState { model.dictationState = controller.state }
    }

    // MARK: - Learn from corrections

    /// After an inserted dictation: watch the target app's field for a hand-fixed word, committed with
    /// Return or by sending. Only when the setting is on and the target is known.
    private func watchForCorrection(after record: DictationRecord) {
        guard let model, model.settings.suggestCorrections, record.inserted else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        // The app this dictation was pasted into (captured when it started) — and no newer dictation
        // started since (B pressed while A was still transcribing: A must not watch during B).
        guard let delivering, delivering.number == dictationsStarted,
              let target = delivering.target, target.bundleID == record.targetAppBundleID,
              target.processID != ownPID else { return }
        correctionWatcher.start(
            insertedText: record.cleanedText, targetPID: target.processID,
            isKnownPair: { [weak self] old, new in
                guard let self else { return true }
                return self.vocabularyStore.userVocabulary.knowsCorrection(old: old, new: new)
                    || self.undoneCorrections.contains(CorrectionCandidate(old: old, new: new))
            },
            onCommit: { [weak self] candidate in
                guard let self, self.model?.settings.suggestCorrections == true else { return }
                self.learnCorrection(candidate)
            })
    }

    /// The fix was committed: old becomes an alias of new (a new entry if new isn't a term yet) right away,
    /// through the same path as Settings › Словарь; the HUD says so and offers «Отменить» for a few seconds.
    private func learnCorrection(_ candidate: CorrectionCandidate) {
        guard let change = vocabularyStore.learn(alias: candidate.old, canonical: candidate.new) else { return }
        vocabularyDidChangeFromLearning()
        FennyLog.shared.info("Correction: added")
        showLearnedNotice(LearnedWord(candidate: candidate, change: change))
    }

    /// «Отменить»: removes exactly what was added and never learns this pair again in this run.
    private func undoLearnedWord(_ learned: LearnedWord) {
        vocabularyStore.unlearn(learned.change)
        vocabularyDidChangeFromLearning()
        undoneCorrections.append(learned.candidate)
        if undoneCorrections.count > Self.undoneCorrectionsCap {
            undoneCorrections.removeFirst(undoneCorrections.count - Self.undoneCorrectionsCap)
        }
        FennyLog.shared.info("Correction: undone")
    }

    /// Saved, replacer rebuilt, Whisper prompt terms and the Settings list updated — once: a changed
    /// Settings list goes through `vocabularyDidChange` (save + rebuild) by itself.
    private func vocabularyDidChangeFromLearning() {
        let rows = vocabularyStore.userVocabulary.entries.map {
            VocabularyRow(id: $0.id, canonical: $0.canonical, spokenForms: $0.aliases)
        }
        if let model, model.vocabulary != rows {
            model.vocabulary = rows
        } else {
            try? vocabularyStore.save()
            rebuildCleaner()
        }
    }

    /// «Fenny  добавлено в словарь  Отменить» at the indicator, with a draining ring like «Вернуть»; stays while
    /// hovered. Never covers a dictation in progress (the word is learned either way).
    private func showLearnedNotice(_ learned: LearnedWord) {
        guard let model else { return }
        switch controller.state {
        case .idle, .error, .cancelled: break
        default: return
        }
        let message = learned.message
        let action = HUDNoticeAction.undoLearnedWord(learned)
        model.dictationState = .error(message)
        model.hudNoticeAction = action // after the state: setting the state clears it
        model.hudNoticeCountdown = UndoCountdown(duration: Self.learnedNoticeSeconds)
        Task { [weak self] in
            while let model = self?.model, model.hudNoticeAction == action,
                  let countdown = model.hudNoticeCountdown, !countdown.isExpired() {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let self, let model = self.model, model.hudNoticeAction == action else { return }
            model.dictationState = self.controller.state
        }
    }

    private func didFinish(_ record: DictationRecord) {
        guard let model else { return }
        lastModelUse = Date()
        // Logged by the controller (`Dictation #N end: …`).
        let handsFree = controller.resultWasHandsFree
        InsightsService.shared.recordDictation(
            text: record.cleanedText, detectedLanguage: record.detectedLanguage,
            speechSeconds: record.audioDuration, handsFree: handsFree)
        lastResult = (record.id, record.cleanedText, Date())
        watchForCorrection(after: record)
        TelemetryService.shared.recordDictation(
            words: TelemetryMath.wordCount(record.cleanedText), speechSeconds: record.audioDuration,
            handsFree: handsFree, language: record.detectedLanguage,
            latencySeconds: record.transcriptionDuration + record.cleaningDuration + record.insertionDuration)
        guard model.settings.historyEnabled else { return }
        historyStore.add(record)
        model.history = historyStore.records.map(Self.row)
    }

    private static func row(_ record: DictationRecord) -> HistoryRow {
        HistoryRow(id: record.id, date: record.date, text: record.cleanedText,
                   rawText: record.rawText == record.cleanedText ? nil : record.rawText,
                   appName: appName(for: record.targetAppBundleID),
                   duration: record.audioDuration)
    }

    private static func appName(for bundleID: String?) -> String? {
        guard let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    // MARK: - Settings

    func settingsDidChange(_ settings: AppSettings) { applySettings(settings) }

    private func applySettings(_ settings: AppSettings) {
        if !settings.suggestCorrections { correctionWatcher.cancel() }
        // Learn-from-corrections checks a fixed word against the languages the user dictates in.
        SpellingDictionary.shared.languages = settings.languages.map(\.rawValue)
        if settings.microphone != microphoneSetting {
            microphoneSetting = settings.microphone
            refreshMicrophones()
        }
        sounds.isEnabled = settings.soundsEnabled
        inserter.options.restoreClipboard = settings.restoreClipboard
        // Turning history off deletes what was saved (the store clears its file); a shorter window
        // prunes right away.
        historyStore.retention = settings.historyRetention
        if let model, model.history.count != historyStore.records.count {
            model.history = historyStore.records.map(Self.row)
        }
        rebuildCleaner()

        if settings.pasteLastShortcutEnabled {
            if !pasteLastShortcut.isRegistered, !pasteLastShortcut.register() {
                FennyLog.shared.info("Paste-last shortcut is taken by another app")
            }
        } else {
            pasteLastShortcut.unregister()
        }

        let trigger: HotkeyTrigger = switch settings.hotkey {
        case .fn: .fn
        case .rightOption: .rightOption
        case .rightCommand: .rightCommand
        }
        let config = HotkeyDecider.Configuration(trigger: trigger, doubleTapEnabled: settings.mode == .both)
        if let hotkey {
            if hotkey.configuration != config {
                // The decider drops any in-flight session on reconfiguration; mirror that.
                controller.cancel(reason: .settingsChanged)
                hotkey.configuration = config
            }
        } else {
            let monitor = HotkeyMonitor(configuration: config)
            monitor.onAction = { [weak self] action in self?.handle(action) }
            // Learn from corrections: Return/Enter commits a hand fix (only a timestamp; the watcher reads
            // the field later, off the main thread — never anything slow inside the tap).
            monitor.onReturnKey = { [weak self] in self?.correctionWatcher.returnKeyPressed() }
            // Any other key: only the time, so a word read before the last keystroke is never final.
            monitor.onKeyActivity = { [weak self] in self?.correctionWatcher.keyActivity() }
            // The key was held but never reached the decider (at most once per press): say so in the HUD.
            monitor.onPressMissed = { [weak self] missed in
                self?.flash(missed == .secureInput
                            ? String(localized: "Диктовка на паузе: активно поле пароля или защищённый ввод")
                            : String(localized: "Клавиша не сработала. Нажмите её ещё раз"), seconds: 4)
            }
            monitor.isDictationActive = { [weak self] in self.map { Self.isRecording($0.controller.state) } ?? false }
            model?.hotkeyKeyCheck = { [weak monitor] in monitor?.liveStatus().map(HotkeyKeyCheck.init) }
            model?.hotkeyReport = { [weak monitor] in monitor.map(HotkeyReport.make) }
            hotkey = monitor
        }
        startHotkeyIfPossible()

        // Only when the toggle itself changes (and once at launch): if the user disabled the login
        // item in System Settings, re-registering on every unrelated settings change would keep
        // popping the "Background item added" notification.
        // Not before onboarding is finished: a fresh install should not add a login item the user
        // has not seen yet.
        // Never from a QA run (a build-folder copy must not become the login item).
        if model?.hasCompletedOnboarding == true, !QARun.isActive,
           appliedLaunchAtLogin != settings.launchAtLogin {
            appliedLaunchAtLogin = settings.launchAtLogin
            let service = SMAppService.mainApp
            if settings.launchAtLogin, service.status != .enabled {
                try? service.register()
            } else if !settings.launchAtLogin, service.status == .enabled {
                try? service.unregister()
            }
        }
    }

    private var appliedLaunchAtLogin: Bool?

    private func rebuildCleaner() {
        guard let model else { return }
        if model.settings.cleanupEnabled {
            controller.cleaner = RuleCleaner(vocabulary: vocabularyStore.effectiveVocabulary)
        } else {
            controller.cleaner = PassthroughCleaner()
        }
    }

    private var hotkeyRunning = false
    /// Consecutive tap-creation failures while TCC already reports the permission as granted.
    private var hotkeyStartFailuresAfterGrant = 0

    private func startHotkeyIfPossible() {
        guard !hotkeyRunning, let hotkey else { return }
        // Creating a keyboard event tap without permission makes macOS show its own "Keystroke Receiving"
        // prompt right away — on a fresh install that pops up at launch, before onboarding reaches the
        // Input Monitoring step. Only try once TCC says we may; refreshPermissions() retries after a grant.
        guard Permissions.status(of: .inputMonitoring) == .granted
                || Permissions.status(of: .accessibility) == .granted else { return }
        do {
            try hotkey.start()
            hotkeyRunning = true
            hotkeyStartFailuresAfterGrant = 0
            model?.hotkeyNeedsRestart = false
            model?.hotkeyActive = true
            FennyLog.shared.info("Hotkey monitor running (input monitoring: \(Permissions.status(of: .inputMonitoring) == .granted ? "granted" : "no"), accessibility: \(Permissions.status(of: .accessibility) == .granted ? "granted" : "no"))")
        } catch {
            // No Input Monitoring yet; retried from refreshPermissions().
        }
    }

    // MARK: - Vocabulary / history

    func vocabularyDidChange(_ rows: [VocabularyRow]) {
        vocabularyStore.userVocabulary = Vocabulary(entries: rows.map {
            VocabularyEntry(id: $0.id, canonical: $0.canonical, aliases: $0.spokenForms)
        })
        try? vocabularyStore.save()
        rebuildCleaner()
    }

    func clearHistory() {
        historyStore.clear()
        lastResult = nil
    }

    /// History, `~/Library/Caches/app.fenny.mac` and unfinished model downloads (`*.download`).
    /// Vocabulary, settings and installed models are left alone.
    func deleteHistoryAndCaches() {
        historyStore.clear()
        lastResult = nil
        controller.discardRecoverableAudio()
        model?.history = []
        let fm = FileManager.default
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first,
           let bundleID = Bundle.main.bundleIdentifier {
            let dir = caches.appending(path: bundleID, directoryHint: .isDirectory)
            for item in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                try? fm.removeItem(at: item)
            }
        }
        if let enumerator = fm.enumerator(at: asrManager.rootDirectory, includingPropertiesForKeys: nil) {
            for case let file as URL in enumerator where file.pathExtension == "download" && downloads.isEmpty {
                try? fm.removeItem(at: file)
            }
        }
    }
    func deleteHistoryItem(id: UUID) {
        historyStore.remove(id: id)
        if lastResult?.id == id { lastResult = nil }
    }

    // MARK: - Lifecycle

    func stopDictation() {
        controller.stopRecording(reason: .button)
    }

    /// HUD × while recording hands-free: exactly what Esc does (audio kept for «Вернуть»).
    func cancelDictation() {
        guard case .recording = controller.state else { return }
        TelemetryService.shared.recordCancel()
        controller.cancel(reason: .escape)
    }

    // MARK: - Undo cancel / paste last

    /// HUD «Вернуть»: the target stays the app the recording started in (`targetApp`); if the user
    /// has switched apps meanwhile, the text goes to the clipboard like any dictation.
    func recoverCancelledDictation() {
        guard controller.hasRecoverableAudio else { return }
        reloadModelIfUnloaded()
        controller.recoverCancelled()
    }

    func setUndoOfferPaused(_ paused: Bool) {
        if paused { controller.pauseUndoOffer() } else { controller.resumeUndoOffer() }
        model?.undoCountdown = controller.undoCountdown
    }

    func pasteLastDictation(fromMenu: Bool) {
        switch controller.state {
        case .idle, .error, .cancelled: break
        default: return // a dictation is in progress
        }
        Task { [weak self] in
            if fromMenu {
                await self?.returnFocusFromMenu()
            } else {
                // ⌃⌥ still held would turn our ⌘V into ⌃⌥⌘V.
                await GlobalShortcut.waitForModifierRelease()
            }
            self?.performPasteLast()
        }
    }

    private func performPasteLast() {
        guard let model else { return }
        if !controller.hasRecoverableAudio, currentLastText == nil {
            flash(String(localized: "Нечего вставлять"))
            return
        }
        if !Permissions.canPostEvents() {
            flash(String(localized: "Включите «Универсальный доступ»"))
            return
        }
        if controller.hasRecoverableAudio, let message = model.asrReadiness.blockingMessage {
            flash(message)
            return
        }
        // Into whatever is in front now — that is the point of "paste again".
        correctionWatcher.cancel()
        targetApp = FrontmostApp.current()
        if controller.hasRecoverableAudio { reloadModelIfUnloaded() }
        let outcome = controller.pasteLast(lastText: currentLastText)
        FennyLog.shared.info("Paste last: \(outcome)")
    }

    /// The last result's text, if it may still be used (see `lastResult`).
    private var currentLastText: String? {
        guard let model else { return nil }
        guard let lastResult else {
            // `lastResult` lives in memory only: after a relaunch the history's newest row (the one
            // the menu shows as «Последняя диктовка») is the last dictation.
            guard model.settings.historyEnabled, let row = model.lastDictation,
                  !row.text.isEmpty else { return nil }
            return row.text
        }
        if !model.settings.historyEnabled,
           Date().timeIntervalSince(lastResult.date) > Self.lastResultLifetimeWithoutHistory {
            self.lastResult = nil
            return nil
        }
        return lastResult.text
    }

    /// The menu popover may have brought Fenny forward: close it and give focus back to the app the
    /// user was in, then wait until it really is in front.
    private func returnFocusFromMenu() async {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for window in NSApp.windows where window.isVisible && String(describing: type(of: window)).contains("MenuBarExtra") {
            window.close()
        }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ownPID,
           let previous = lastExternalApp,
           let app = NSRunningApplication(processIdentifier: previous.processID) {
            app.activate()
        }
        for _ in 0..<50 where NSWorkspace.shared.frontmostApplication?.processIdentifier == ownPID {
            try? await Task.sleep(for: .milliseconds(20))
        }
        // Let the app make its window key again before ⌘V arrives.
        try? await Task.sleep(for: .milliseconds(150))
    }

    func willTerminate() {
        correctionWatcher.cancel()
        permissionTimer?.invalidate()
        permissionTimer = nil
        maintenanceTimer?.invalidate()
        maintenanceTimer = nil
        controller.cancelEverything(reason: .quit)
        controller.discardRecoverableAudio()
        pasteLastShortcut.unregister()
        hotkey?.stop()
        for task in downloads.values { task.cancel() }
        downloads.removeAll()
        prepareTask?.cancel()
        deviceObserver = nil
        microphoneRefresh?.cancel()
        microphoneReset?.cancel()
        recorder.teardownEngine()
        // Last: let MLX close its GPU encoder, or exit() crashes in MLX's destructors (MLXShutdown). It also stops
        // window decodes still queued for this recording: their drop above runs in a task that cannot run now.
        if !MLXShutdown.finishGPUWork() { FennyLog.shared.info("Quit: MLX work still running after the wait") }
    }

    // MARK: - Permissions

    func refreshPermissions() {
        guard let model else { return }
        func map(_ status: FennySystem.PermissionStatus) -> PermissionStatus {
            switch status {
            case .granted: .granted
            case .denied: .denied
            case .notDetermined: .unknown
            }
        }
        let state = PermissionsState(
            microphone: map(Permissions.status(of: .microphone)),
            accessibility: map(Permissions.status(of: .accessibility)),
            inputMonitoring: map(Permissions.status(of: .inputMonitoring))
        )
        if model.permissions != state { model.permissions = state }
        if state.microphone == .granted { prepareRecorderIfNeeded() }

        // Start (or retry) the keyboard tap as soon as the system says we may. If it keeps failing
        // although TCC says "granted", macOS wants the process restarted (Input Monitoring is
        // applied at launch) — tell the user instead of letting them wonder why fn does nothing.
        if hotkeyRunning {
            checkHotkeyHealth(permitted: state.inputMonitoring == .granted || state.accessibility == .granted)
            return
        }
        if state.inputMonitoring == .granted || state.accessibility == .granted {
            startHotkeyIfPossible()
            if !hotkeyRunning {
                hotkeyStartFailuresAfterGrant += 1
                let needsRestart = hotkeyStartFailuresAfterGrant >= 2
                if model.hotkeyNeedsRestart != needsRestart { model.hotkeyNeedsRestart = needsRestart }
            }
        } else {
            hotkeyStartFailuresAfterGrant = 0
            if model.hotkeyNeedsRestart { model.hotkeyNeedsRestart = false }
        }
    }

    /// The running tap can die under us: macOS invalidates it when Input Monitoring / Accessibility is
    /// toggled off (and does not revive it when toggled back on), or stops feeding it. 0.2.3 kept
    /// saying "working" while fn did nothing until a relaunch. Permission gone → stop, so a re-grant
    /// builds a fresh tap; otherwise the monitor re-enables or rebuilds a dead one.
    private func checkHotkeyHealth(permitted: Bool) {
        guard let hotkey else { return }
        guard permitted else {
            controller.cancel(reason: .settingsChanged)
            hotkey.stop()
            markHotkeyStopped()
            FennyLog.shared.info("Hotkey monitor stopped: permission revoked")
            return
        }
        switch hotkey.checkHealth() {
        case .ok: break
        case .reenabled:
            FennyLog.shared.info("Hotkey: event tap was off, re-enabled")
        case .rebuilt(let reason):
            FennyLog.shared.info("Hotkey: event tap rebuilt (\(reason))")
        case .failed(let reason):
            markHotkeyStopped()
            FennyLog.shared.error("Hotkey: event tap dead (\(reason)), rebuild failed")
        }
    }

    private func markHotkeyStopped() {
        hotkeyRunning = false
        hotkeyStartFailuresAfterGrant = 0
        model?.hotkeyActive = false
    }

    func requestPermission(_ kind: PermissionKind) {
        switch kind {
        case .microphone:
            Task { _ = await Permissions.requestMicrophone(); self.refreshPermissions() }
        case .accessibility:
            // AXIsProcessTrustedWithOptions(prompt) registers Fenny in the Accessibility list.
            _ = Permissions.requestAccessibility()
        case .inputMonitoring:
            // CGRequestListenEventAccess registers Fenny in the Input Monitoring list.
            _ = Permissions.requestInputMonitoring()
        }
        refreshPermissions()
    }

    func openPermissionSettings(_ kind: PermissionKind) {
        let systemKind: FennySystem.PermissionKind = switch kind {
        case .microphone: .microphone
        case .accessibility: .accessibility
        case .inputMonitoring: .inputMonitoring
        }
        // Just the pane: the system prompt (which lists Fenny there) is shown by requestPermission.
        Permissions.openSystemSettings(for: systemKind)
    }

    // MARK: - Models

    private func refreshModels() {
        guard let model else { return }
        // The UI shows `models.first` as the speech model: the one dictation actually uses goes first.
        let active = asrModelID
        let catalog = MLXWhisperModelManager.catalog.sorted { a, b in (a.id == active) && (b.id != active) }
        model.models = catalog.map { asr in
            let previous = model.models.first { $0.id == asr.id }
            let status: ModelStatus
            if let previous, previous.status.isDownloading, downloads[asr.id] != nil {
                status = previous.status
            } else {
                status = asrManager.isInstalled(asr.id) ? .installed : .notInstalled
            }
            return ModelRow(id: asr.id, title: UserFacingText.modelTitle(asr),
                            sizeBytes: previous?.sizeBytes ?? asr.approximateSize,
                            status: status, recommended: asr.id == active,
                            downloadFailure: status == .notInstalled ? previous?.downloadFailure : nil)
        }
        refreshReadinessFromDisk()
        Task {
            for asr in MLXWhisperModelManager.catalog where asrManager.isInstalled(asr.id) {
                let size = asrManager.sizeOnDisk(asr.id)
                if size > 0, let i = model.models.firstIndex(where: { $0.id == asr.id }) {
                    model.models[i].sizeBytes = size
                }
            }
        }
    }

    /// Readiness for the "no model yet" cases; the prepare task owns the other states.
    private func refreshReadinessFromDisk() {
        guard let model, prepareTask == nil, !transcriberPrepared, !modelUnloadedWhileIdle else { return }
        if asrManager.isInstalled(asrModelID) { return }
        let next: ASRReadiness = downloads[asrModelID] != nil ? .downloading : .notInstalled
        if model.asrReadiness != next { model.asrReadiness = next }
    }

    private func setStatus(_ id: String, _ status: ModelStatus) {
        guard let model, let i = model.models.firstIndex(where: { $0.id == id }) else { return }
        model.models[i].status = status
    }

    func downloadModel(id: String) {
        guard downloads[id] == nil else { return }
        FennyLog.shared.info("Model download started: \(id)")
        if let model, let i = model.models.firstIndex(where: { $0.id == id }) { model.models[i].downloadFailure = nil }
        setStatus(id, .downloading(progress: 0))
        if id == asrModelID { model?.asrReadiness = .downloading }
        let manager = asrManager
        downloads[id] = Task { [weak self] in
            do {
                _ = try await manager.download(id) { progress in
                    Task { @MainActor in
                        guard let self, self.downloads[id] != nil else { return }
                        self.setStatus(id, .downloading(progress: progress))
                    }
                }
                guard let self else { return }
                FennyLog.shared.info("Model download finished: \(id)")
                self.downloads[id] = nil
                self.refreshModels()
                // Migration: the 8-bit default just arrived next to the legacy fp16 checkpoint.
                self.switchTranscriberIfModelChanged()
                self.prepareTranscriberIfInstalled()
            } catch {
                guard let self else { return }
                self.downloads[id] = nil
                self.refreshModels()
                // A user's "Отменить" is not an error worth a red HUD.
                guard !Task.isCancelled, let failure = ModelDownloadFailure.classify(error) else {
                    FennyLog.shared.info("Model download cancelled: \(id)")
                    return
                }
                FennyLog.shared.error("Model download failed: \(id): \(failure.code) (\(ErrorCode.code(for: error)))")
                TelemetryService.shared.recordError(failure.code)
                if let model = self.model, let i = model.models.firstIndex(where: { $0.id == id }) {
                    model.models[i].downloadFailure = failure
                }
                self.flash(String(localized: "Не удалось скачать модель"))
            }
        }
    }

    func cancelDownload(id: String) {
        downloads[id]?.cancel()
        downloads[id] = nil
        refreshModels()
    }

    /// Deletes the model files. Dictation stops working until it is downloaded again.
    func deleteModel(id: String) {
        // The loaded model's files are about to go: drop it first. A dictation in flight would need
        // it (and must never fall back to a download).
        let old = dropTranscriber(replacementModelID: asrModelID)
        Task {
            await old.unload()
            try? asrManager.delete(id)
            // Whatever is installed now (nothing, or the other checkpoint) decides the model.
            switchTranscriberIfModelChanged()
            refreshModels()
        }
    }

    /// Replaces the transcriber with one for `replacementModelID`, cancelling any load in flight;
    /// returns the old one for the caller to unload.
    private func dropTranscriber(replacementModelID: String) -> MLXWhisperTranscriber {
        // The transcriber is about to change: nothing in flight may keep using the old one.
        controller.cancelEverything(reason: .modelChanged)
        prepareTask?.cancel()
        prepareTask = nil
        reloadTask?.cancel()
        reloadTask = nil
        transcriberPrepared = false
        modelUnloadedWhileIdle = false
        let old = transcriber
        transcriber = makeTranscriber(modelID: replacementModelID)
        controller.transcriber = transcriber
        return old
    }

    /// The installed set changed (download or delete): if `asrModelID` now resolves to a different
    /// checkpoint than the transcriber holds, swap it (and release the old model).
    private func switchTranscriberIfModelChanged() {
        let wanted = asrModelID
        guard transcriberModelID != wanted else { return }
        FennyLog.shared.info("Switching the ASR model \(transcriberModelID) → \(wanted)")
        let old = dropTranscriber(replacementModelID: wanted)
        Task { await old.unload() }
    }

    func retryModelPreparation() { prepareTranscriberIfInstalled() }

    private var transcriberPrepared = false
    private var prepareTask: Task<Void, Never>?

    private static let preparedModelsKey = "FennyPreparedASRModelIDs"
    /// Models that completed a prepare on this Mac at least once (the very first load is slower).
    private var preparedModelIDs: Set<String> {
        get { Set(AppDefaults.current.stringArray(forKey: Self.preparedModelsKey) ?? []) }
        set { AppDefaults.current.set(Array(newValue).sorted(), forKey: Self.preparedModelsKey) }
    }

    /// Loads + warms up the model in the background so the first dictation is fast, publishing
    /// readiness so every screen can say "Готовлю модель…" instead of looking stuck.
    private func prepareTranscriberIfInstalled() {
        guard let model else { return }
        let modelID = asrModelID
        guard asrManager.isInstalled(modelID) else { refreshReadinessFromDisk(); return }
        if transcriberPrepared { model.asrReadiness = .ready; return }
        guard prepareTask == nil else { return }

        let firstTime = !preparedModelIDs.contains(modelID)
        model.asrReadiness = .preparing(firstTime: firstTime)
        let transcriber = self.transcriber
        prepareTask = Task { [weak self] in
            let t0 = Date()
            do {
                try await transcriber.prepare { _ in }
                guard let self, self.transcriber === transcriber else { return } // model deleted meanwhile
                FennyLog.shared.info(String(format: "ASR model %@ ready in %.1fs%@", modelID, Date().timeIntervalSince(t0),
                                             firstTime ? " (first time on this Mac)" : ""))
                self.transcriberPrepared = true
                self.modelUnloadedWhileIdle = false
                self.lastModelUse = Date()
                self.preparedModelIDs.insert(modelID)
                self.prepareTask = nil
                self.model?.asrReadiness = .ready
            } catch {
                guard let self, self.transcriber === transcriber else { return }
                FennyLog.shared.error("ASR prepare failed: \(ErrorCode.code(for: error))")
                TelemetryService.shared.recordError("prepare.\(ErrorCode.code(for: error))")
                self.prepareTask = nil
                self.model?.asrReadiness = .failed(UserFacingText.message(for: error))
            }
        }
    }

    // MARK: - Freeing memory while idle

    /// After this long without a dictation the model (~0.9 GB of memory) is released.
    static let idleUnloadInterval: TimeInterval = {
        #if FENNY_QA
        // QA builds: `-FennyIdleUnloadSeconds 20` to exercise the unload/reload path quickly.
        if let s = LaunchArguments.string("FennyIdleUnloadSeconds"), let v = TimeInterval(s), v > 0 { return v }
        #endif
        return 30 * 60
    }()

    private var lastModelUse = Date()
    /// The model was released to save memory; readiness stays "ready" because the next press
    /// reloads it while the user is speaking.
    private var modelUnloadedWhileIdle = false
    private var reloadTask: Task<Void, Never>?

    private func unloadModelIfIdle(now: Date = Date(), ignoringSetting: Bool = false) {
        guard let model, model.settings.unloadModelWhenIdle || ignoringSetting, transcriberPrepared,
              prepareTask == nil, reloadTask == nil, controller.state == .idle,
              now.timeIntervalSince(lastModelUse) >= Self.idleUnloadInterval else { return }
        transcriberPrepared = false
        modelUnloadedWhileIdle = true
        let transcriber = self.transcriber
        FennyLog.shared.info(String(format: "Unloading the ASR model after %.0f min idle", now.timeIntervalSince(lastModelUse) / 60))
        Task { await transcriber.unload() }
    }

    /// Called on the press that starts a recording: loading takes a couple of seconds, which mostly
    /// overlaps with the user speaking. `transcribe` waits for this same load if it is still running.
    private func reloadModelIfUnloaded() {
        guard modelUnloadedWhileIdle, reloadTask == nil else { return }
        modelUnloadedWhileIdle = false
        let transcriber = self.transcriber
        reloadTask = Task { [weak self] in
            defer { if self?.transcriber === transcriber { self?.reloadTask = nil } }
            let t0 = Date()
            do {
                try await transcriber.prepare { _ in }
                guard let self, self.transcriber === transcriber else { return }
                FennyLog.shared.info(String(format: "ASR model reloaded in %.1fs", Date().timeIntervalSince(t0)))
                self.transcriberPrepared = true
                self.lastModelUse = Date()
            } catch {
                guard let self, self.transcriber === transcriber else { return }
                FennyLog.shared.error("ASR reload failed: \(ErrorCode.code(for: error))")
                if !(error is CancellationError) {
                    self.model?.asrReadiness = .failed(UserFacingText.message(for: error))
                }
            }
        }
    }

    // MARK: - Debug: run a file through the live pipeline

    // QA builds only (FENNY_QA); the build users get must not contain it.
    #if FENNY_QA

    /// Unloads the model the way the idle timer does, then reloads it the way the next press does,
    /// printing memory footprint and the reload time.
    func measureReloadForDebug() async {
        let before = DebugMemory.footprintMB
        lastModelUse = .distantPast
        unloadModelIfIdle(ignoringSetting: true)
        try? await Task.sleep(for: .seconds(2))
        let unloaded = DebugMemory.footprintMB
        let t0 = Date()
        reloadModelIfUnloaded()
        await reloadTask?.value
        let reload = Date().timeIntervalSince(t0)
        DebugLog.line(String(format: "reload:   memory %.0f MB → unloaded %.0f MB → reloaded %.0f MB · reload %.2f s (%@)",
                             before, unloaded, DebugMemory.footprintMB, reload, transcriberPrepared ? "ok" : "FAILED"))
        // The first dictation after a reload must still work.
        if let file = LaunchArguments.string(TranscribeFileDebug.pathKey) {
            let url = URL(fileURLWithPath: file)
            let audio = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil))?
                .first { $0.lastPathComponent.hasPrefix("ru1") } ?? url
            _ = await transcribeFileForDebug(at: audio)
        }
    }

    /// `-FennyTranscribeFile /path.wav`: waits for the model, then runs the file through the same
    /// transcriber and cleaner the controller uses. Prints raw/cleaned text and timings.
    /// Returns false when anything failed (for the process exit code).
    func transcribeFileForDebug(at url: URL, languages: [DictationLanguage]? = nil) async -> Bool {
        // Wait for readiness (prepare may be running since launch).
        while let model, !model.asrReadiness.isReady {
            switch model.asrReadiness {
            case .notInstalled, .failed:
                let what = model.asrReadiness.detail ?? model.asrReadiness.title
                DebugLog.line("ERROR: модель \(asrModelID) не готова: \(what)")
                return false
            default:
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        let buffer: AudioBuffer
        do {
            buffer = try DebugAudioFile.load(url)
        } catch {
            DebugLog.line("ERROR: не удалось прочитать \(url.path): \(error)")
            return false
        }
        var context = controller.contextProvider()
        if let languages { context.languages = languages }  // QA: `-FennyLanguages es,en`
        let clock = ContinuousClock()
        do {
            let t0 = clock.now
            let transcription = try await controller.transcriber.transcribe(buffer, context: context)
            let asrTime = clock.now - t0
            let raw = transcription.text.trimmed
            let t1 = clock.now
            let cleaned = try await controller.cleaner.clean(raw, context: context)
            let cleanTime = clock.now - t1
            let cleanupLabel = model?.settings.cleanupEnabled == true ? "rules" : "off"
            DebugLog.line("file:     \(url.path)")
            DebugLog.line("audio:    \(String(format: "%.2f", buffer.duration)) s · model \(asrModelID) · lang \(transcription.detectedLanguage ?? "?") · cleanup \(cleanupLabel)")
            DebugLog.line("raw:      \(raw)")
            DebugLog.line("cleaned:  \(cleaned)")
            DebugLog.line("timings:  asr \(String(format: "%.2f", asrTime.seconds)) s · clean \(String(format: "%.3f", cleanTime.seconds)) s")
            return true
        } catch {
            DebugLog.line("ERROR: \(url.lastPathComponent): \(error.localizedDescription)")
            return false
        }
    }
    #endif
}

/// Used when the user turns cleanup off: text goes in exactly as recognized.
struct PassthroughCleaner: TextCleaner {
    func clean(_ text: String, context: DictationContext) async throws -> String { text }
}

extension String {
    fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension Duration {
    fileprivate var seconds: TimeInterval {
        let (s, attos) = components
        return TimeInterval(s) + TimeInterval(attos) / 1e18
    }
}
