import Foundation
import Observation
import FennyCore

/// «Помогать улучшать Fenny»: daily statistics and automatic crash reports.
///
/// Off until setup asks («Да» is preselected there). While off, nothing is counted and the local queue does
/// not exist (turning it off deletes it). Without an endpoint (builds from source) it can't be on. While
/// on, per-day aggregates are queued in Application Support and sent at most once a day as one HTTPS POST
/// to `AppLinks.telemetryEndpoint` (FENNY_TELEMETRY_URL). No text, audio, app names, window titles or file
/// paths ever enter the queue. Wire format: docs/telemetry.md.
@MainActor
@Observable
final class TelemetryService {
    /// Replaced by `AppContainer` before anything else uses it (QA runs get a scratch folder and no network).
    static var shared = TelemetryService(directory: TelemetryStore.defaultDirectory, networkAllowed: false)

    private(set) var isEnabled = false
    /// Last successful send (for Settings).
    private(set) var lastSentAt: Date?
    /// Bumped on every change, so Settings re-reads the preview.
    private(set) var revision = 0

    /// The model id, interface language, … for each payload (set by the app).
    @ObservationIgnored var contextProvider: () -> TelemetryContext = {
        TelemetryContext(appVersion: SystemInfo.appVersion, appBuild: SystemInfo.appBuild,
                         macOSMajor: SystemInfo.macOSMajor, chipFamily: SystemInfo.chipFamily,
                         interfaceLanguage: SystemInfo.interfaceLanguage, modelID: "unknown")
    }

    @ObservationIgnored private let store: TelemetryStore
    @ObservationIgnored private let networkAllowed: Bool
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var sending = false

    init(directory: URL, networkAllowed: Bool) {
        store = TelemetryStore(directory: directory)
        self.networkAllowed = networkAllowed
        lastSentAt = store.state.lastSentAt
    }

    /// False in builds without a statistics server: nothing is counted, and the UI doesn't offer it.
    static var isAvailable: Bool { AppLinks.telemetryEndpoint != nil }
    var endpoint: URL? { AppLinks.telemetryEndpoint }
    var installID: String { store.state.installID.uuidString.lowercased() }

    // MARK: Consent

    /// Applies the user's choice. `false` forgets everything collected so far.
    func setEnabled(_ choice: Bool) {
        let enabled = choice && Self.isAvailable
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if enabled {
            FennyLog.shared.info("Usage statistics: on")
            startTimer()
        } else {
            timer?.invalidate()
            timer = nil
            if store.hasPendingData || store.state.today != nil || store.state.lastSentAt != nil {
                FennyLog.shared.info("Usage statistics: off, local queue deleted")
            }
            store.reset()
            lastSentAt = nil
        }
        revision += 1
    }

    func regenerateInstallID() {
        store.regenerateInstallID()
        FennyLog.shared.info("Usage statistics: new install id")
        revision += 1
    }

    // MARK: Recording (no-ops while off)

    func recordDictation(words: Int, speechSeconds: Double, handsFree: Bool, language: String?, latencySeconds: Double) {
        guard isEnabled else { return }
        store.recordDictation(words: words, speechSeconds: speechSeconds, handsFree: handsFree,
                              language: language, latencySeconds: latencySeconds)
        revision += 1
    }

    func recordCancel() {
        guard isEnabled else { return }
        store.recordCancel()
        revision += 1
    }

    func recordError(_ code: String) {
        guard isEnabled else { return }
        store.recordError(code)
        revision += 1
    }

    /// Queues sanitized crash reports found at launch (only while on).
    func queueCrashReports(_ files: [CrashReportFile]) {
        guard isEnabled else { return }
        for file in files.prefix(TelemetryStore.maxPendingCrashes) {
            guard let text = try? String(contentsOf: file.url, encoding: .utf8) else { continue }
            store.addCrash(CrashEntry(fileName: file.fileName, capturedAt: file.date,
                                      report: CrashReportSanitizer.sanitize(text)))
        }
        revision += 1
    }

    // MARK: What is sent (Settings)

    /// The last payload the server accepted, exactly as sent.
    var lastSentPayloadJSON: String? { store.lastSentPayload() }

    /// What the next send would look like right now (pending days and crashes; may be empty).
    var nextPayloadJSON: String {
        let payload = store.preview(context: contextProvider())
        return (try? payload.encoded()).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    var pendingDayCount: Int { store.state.pendingDays.count }
    var pendingCrashCount: Int { store.state.pendingCrashes.count }

    // MARK: Sending

    private func startTimer() {
        timer?.invalidate()
        // A minute after launch/enabling, then hourly; the store decides whether a day has passed.
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendIfDue() }
        }
        timer?.tolerance = 5 * 60
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            self?.sendIfDue()
        }
    }

    func sendIfDue(now: Date = Date()) {
        guard isEnabled, networkAllowed, !sending, let endpoint else { return }
        guard store.shouldSend(now: now), let payload = store.makePayload(context: contextProvider(), now: now),
              let body = try? payload.encoded(pretty: false) else { return }
        sending = true
        store.markAttempt(now: now)
        Task { [weak self] in
            let ok = await Self.post(body, to: endpoint)
            guard let self else { return }
            self.sending = false
            if ok {
                self.store.markSent(payload)
                self.lastSentAt = self.store.state.lastSentAt
                FennyLog.shared.info("Usage statistics sent: \(payload.days.count) day(s), \(payload.crashes.count) crash report(s)")
            } else {
                FennyLog.shared.info("Usage statistics: send failed, will retry later")
            }
            self.revision += 1
        }
    }

    private nonisolated static func post(_ body: Data, to url: URL) async -> Bool {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        // No OS/CFNetwork version in the User-Agent (same as the model download).
        config.httpAdditionalHeaders = ["User-Agent": "Fenny"]
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(http.statusCode)
    }
}
