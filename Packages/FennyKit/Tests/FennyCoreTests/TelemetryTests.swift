import Foundation
import Testing
@testable import FennyCore

private func tempDir() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "fenny-telemetry-\(UUID().uuidString)", directoryHint: .isDirectory)
}

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()

private let day1 = Date(timeIntervalSince1970: 1_762_560_000) // 2025-11-08 00:00 UTC
private let day2 = day1.addingTimeInterval(86_400)
private let context = TelemetryContext(appVersion: "0.1.0", appBuild: "1", macOSMajor: 15, chipFamily: "M2",
                                       interfaceLanguage: "ru", modelID: "mlx-community/whisper-large-v3-turbo-8bit")

@Suite struct TelemetryMathTests {
    @Test func percentiles() {
        #expect(TelemetryMath.percentile([], 0.5) == 0)
        #expect(TelemetryMath.percentile([7], 0.9) == 7)
        #expect(TelemetryMath.percentile([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 0.5) == 5)
        #expect(TelemetryMath.percentile([10, 9, 8, 7, 6, 5, 4, 3, 2, 1], 0.9) == 9)
    }

    @Test func wordsCountIgnoresPunctuation() {
        #expect(TelemetryMath.wordCount("Привет, мир — hello world!") == 4)
        #expect(TelemetryMath.wordCount("  ") == 0)
    }

    @Test func languageBuckets() {
        #expect(TelemetryMath.languageBucket("ru") == "ru")
        #expect(TelemetryMath.languageBucket("EN") == "en")
        #expect(TelemetryMath.languageBucket("de") == "de")
        #expect(TelemetryMath.languageBucket("ja") == "other")
        #expect(TelemetryMath.languageBucket(nil) == "other")
    }

    @Test func chipFamily() {
        #expect(TelemetryEnvironment.chipFamily(fromBrand: "Apple M2 Pro") == "M2")
        #expect(TelemetryEnvironment.chipFamily(fromBrand: "Apple M1") == "M1")
        #expect(TelemetryEnvironment.chipFamily(fromBrand: "Apple M4 Max") == "M4")
        #expect(TelemetryEnvironment.chipFamily(fromBrand: "Intel(R) Core(TM) i9") == "Intel")
        #expect(TelemetryEnvironment.chipFamily(fromBrand: nil) == "unknown")
    }

    @Test func endpointMustBeRealHTTPS() {
        #expect(TelemetryEndpoint.url(from: nil) == nil)
        #expect(TelemetryEndpoint.url(from: "") == nil)
        #expect(TelemetryEndpoint.url(from: "$(FENNY_TELEMETRY_URL)") == nil)
        #expect(TelemetryEndpoint.url(from: "http://stats.fenny.app/v1") == nil)
        #expect(TelemetryEndpoint.url(from: "https://example.com/v1") == nil)
        #expect(TelemetryEndpoint.url(from: "https://TODO.fenny.app") == nil)
        #expect(TelemetryEndpoint.url(from: "https://stats.fenny.app/v1/usage")?.host() == "stats.fenny.app")
    }
}

private enum SampleError: Error { case plain, withPayload(String) }
private struct StructError: Error { var path = "/Users/alice/secret" }

@Suite struct ErrorCodeTests {
    @Test func codesNeverCarryMessages() {
        #expect(ErrorCode.code(for: SampleError.plain) == "SampleError.plain")
        #expect(ErrorCode.code(for: SampleError.withPayload("/Users/alice/x")) == "SampleError.withPayload")
        #expect(ErrorCode.code(for: StructError()) == "StructError")
        #expect(ErrorCode.code(for: URLError(.timedOut)) == "URLError.-1001")
        #expect(ErrorCode.code(for: CancellationError()) == "CancellationError")
        #expect(ErrorCode.code(for: NSError(domain: NSPOSIXErrorDomain, code: 28)) == "NSPOSIXErrorDomain.28")
    }
}

@Suite @MainActor struct TelemetryStoreTests {
    @Test func aggregatesADayAndReportsItTheNextDay() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TelemetryStore(directory: dir, calendar: utc)
        store.recordDictation(words: 10, speechSeconds: 4.24, handsFree: false, language: "ru", latencySeconds: 0.4, now: day1)
        store.recordDictation(words: 5, speechSeconds: 2, handsFree: true, language: "en", latencySeconds: 0.8, now: day1)
        store.recordDictation(words: 1, speechSeconds: 1, handsFree: false, language: nil, latencySeconds: 1.2, now: day1)
        store.recordDictation(words: 2, speechSeconds: 1, handsFree: false, language: "es", latencySeconds: 0.5, now: day1)
        store.recordCancel(now: day1)
        store.recordError("URLError.-1009", now: day1)
        store.recordError("URLError.-1009", now: day1)

        // Same day: nothing finished yet.
        #expect(store.makePayload(context: context, now: day1.addingTimeInterval(3_600)) == nil)

        let payload = try #require(store.makePayload(context: context, now: day2))
        #expect(payload.days.count == 1)
        let day = payload.days[0]
        #expect(day.date == "2025-11-08")
        #expect(day.dictations == 4)
        #expect(day.words == 18)
        #expect(day.speechSeconds == 8.2)
        #expect(day.hold == 3)
        #expect(day.handsFree == 1)
        #expect(day.cancels == 1)
        #expect(day.errors == ["URLError.-1009": 2])
        #expect(day.languages == .init(ru: 1, en: 1, other: 1, es: 1, de: 0, fr: 0, pt: 0))
        #expect(day.latencyMs == .init(median: 500, p90: 1_200))
        #expect(payload.chipFamily == "M2")
        #expect(payload.schema == 2)
    }

    @Test func payloadJSONHasOnlyDocumentedKeys() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TelemetryStore(directory: dir, calendar: utc)
        store.recordDictation(words: 3, speechSeconds: 1, handsFree: false, language: "ru", latencySeconds: 0.3, now: day1)
        let payload = try #require(store.makePayload(context: context, now: day2))
        let json = try #require(try JSONSerialization.jsonObject(with: payload.encoded()) as? [String: Any])
        #expect(Set(json.keys) == ["schema", "install_id", "sent_at", "app_version", "app_build", "macos_major",
                                   "chip_family", "interface_language", "model_id", "days", "crashes"])
        let day = try #require((json["days"] as? [[String: Any]])?.first)
        #expect(Set(day.keys) == ["date", "dictations", "words", "speech_seconds", "hold", "hands_free", "cancels",
                                  "errors", "languages", "latency_ms"])
        // Latency samples stay local.
        #expect(!String(decoding: try payload.encoded(), as: UTF8.self).contains("latenciesMs"))
    }

    @Test func sendPolicy() {
        var state = TelemetryStore.State()
        let now = day2
        #expect(!TelemetryStore.shouldSend(state: state, now: now)) // nothing to send
        state.pendingCrashes = [CrashEntry(fileName: "a.ips", capturedAt: day1, report: "{}")]
        #expect(TelemetryStore.shouldSend(state: state, now: now))
        state.lastSentAt = now.addingTimeInterval(-3_600)
        #expect(!TelemetryStore.shouldSend(state: state, now: now)) // once a day
        state.lastSentAt = now.addingTimeInterval(-25 * 3_600)
        state.lastAttemptAt = now.addingTimeInterval(-600)
        #expect(!TelemetryStore.shouldSend(state: state, now: now)) // failed 10 min ago
        state.lastAttemptAt = now.addingTimeInterval(-2 * 3_600)
        #expect(TelemetryStore.shouldSend(state: state, now: now))
    }

    @Test func markSentDropsSentDataAndKeepsACopy() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TelemetryStore(directory: dir, calendar: utc)
        store.recordDictation(words: 1, speechSeconds: 1, handsFree: false, language: "ru", latencySeconds: 0.2, now: day1)
        let payload = try #require(store.makePayload(context: context, now: day2))
        store.markSent(payload, now: day2)
        #expect(!store.hasPendingData)
        #expect(store.lastSentPayload()?.contains("\"install_id\"") == true)
        // Persisted: a new instance sees the same state.
        #expect(TelemetryStore(directory: dir, calendar: utc).state.lastSentAt == day2)
    }

    @Test func queuesAreCapped() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TelemetryStore(directory: dir, calendar: utc)
        for i in 0..<40 {
            store.recordCancel(now: day1.addingTimeInterval(Double(i) * 86_400))
        }
        store.rollOver(now: day1.addingTimeInterval(41 * 86_400))
        #expect(store.state.pendingDays.count == TelemetryStore.maxPendingDays)
        for i in 0..<5 {
            store.addCrash(CrashEntry(fileName: "c\(i).ips", capturedAt: day1, report: ""))
        }
        #expect(store.state.pendingCrashes.map(\.fileName) == ["c2.ips", "c3.ips", "c4.ips"])
        for i in 0..<100 { store.recordError("E\(i)", now: day1.addingTimeInterval(41 * 86_400)) }
        #expect(store.state.today?.errors.count == 50)
    }

    @Test func resetForgetsEverythingAndRegeneratesID() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TelemetryStore(directory: dir, calendar: utc)
        let id = store.state.installID
        store.recordCancel(now: day1)
        store.reset()
        #expect(store.state.today == nil)
        #expect(store.state.installID != id)
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        let before = store.state.installID
        store.regenerateInstallID()
        #expect(store.state.installID != before)
    }
}
