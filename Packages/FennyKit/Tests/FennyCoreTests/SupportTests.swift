import Foundation
import Testing
@testable import FennyCore

private func tempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "fenny-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite struct FennyLogTests {
    @Test func writesAndTailsLines() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = FennyLog(directory: dir)
        for i in 0..<10 { log.info("line \(i)") }
        let tail = log.tail(3)
        #expect(tail.count == 3)
        #expect(tail[0].hasSuffix("INFO line 7"))
        #expect(tail[2].hasSuffix("INFO line 9"))
    }

    @Test func rotatesAndStillTailsAcrossFiles() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = FennyLog(directory: dir, maxBytes: 400)
        for i in 0..<40 { log.error("entry \(i)") }
        #expect(FileManager.default.fileExists(atPath: log.rotatedFileURL.path))
        let size = (try? FileManager.default.attributesOfItem(atPath: log.fileURL.path))?[.size] as? Int ?? 0
        #expect(size <= 400)
        let tail = log.tail(5)
        #expect(tail.last?.hasSuffix("ERROR entry 39") == true)
        #expect(tail.count == 5)
    }

    @Test func multilineMessagesStayOneLine() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = FennyLog(directory: dir)
        log.info("a\nb")
        #expect(log.tail().count == 1)
    }
}

@Suite struct CrashReportTests {
    @Test func recognizesOnlyFennyReports() {
        #expect(CrashReportScanner.isFennyReport("Fenny-2026-11-08-094050.ips"))
        #expect(CrashReportScanner.isFennyReport("Fenny_2026-11-08-094050.ips"))
        #expect(!CrashReportScanner.isFennyReport("FennyHelper-2026-11-08.ips"))
        #expect(!CrashReportScanner.isFennyReport("Safari-2026-11-08-094050.ips"))
        #expect(!CrashReportScanner.isFennyReport("Fenny-2026-11-08-094050.diag"))
    }

    /// The official app and a build from source must not pick up each other's crashes.
    @Test func tellsTheOfficialAppFromASourceBuild() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, id) in [("Fenny-1.ips", "app.fenny.mac"), ("Fenny-2.ips", "app.fenny.mac.source")] {
            FileManager.default.createFile(atPath: dir.appending(component: name).path,
                                           contents: Data("{\"app_name\":\"Fenny\",\"bundleID\":\"\(id)\"}\n{\"pid\":1}".utf8))
        }
        FileManager.default.createFile(atPath: dir.appending(component: "Fenny-3.ips").path, contents: Data("broken".utf8))
        #expect(Set(CrashReportScanner.find(in: [dir], bundleIdentifier: "app.fenny.mac").map(\.fileName))
                == ["Fenny-1.ips", "Fenny-3.ips"])
        #expect(CrashReportScanner.find(in: [dir], bundleIdentifier: "app.fenny.mac.source").map(\.fileName) == ["Fenny-2.ips"])
    }

    @Test func findsNewestFirstAndFiltersByDate() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default
        let old = dir.appending(component: "Fenny-old.ips")
        let new = dir.appending(component: "Fenny-new.ips")
        let other = dir.appending(component: "Other-new.ips")
        for url in [old, new, other] { fm.createFile(atPath: url.path, contents: Data("{}".utf8)) }
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: old.path)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 3_000)], ofItemAtPath: new.path)
        let all = CrashReportScanner.find(in: [dir])
        #expect(all.map(\.fileName) == ["Fenny-new.ips", "Fenny-old.ips"])
        let since = CrashReportScanner.find(in: [dir], since: Date(timeIntervalSince1970: 2_000))
        #expect(since.map(\.fileName) == ["Fenny-new.ips"])
    }

    @Test func sanitizerRemovesHomeUserAndDeviceIDs() {
        let ips = """
        {"procPath" : "\\/Users\\/alice\\/Applications\\/Fenny.app",
         "crashReporterKey" : "00000000-1111-2222-3333-444444444444",
         "storeInfo" : {"deviceIdentifierForVendor":"AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"},
         "sleepWakeUUID" : "12345678", "userID" : 501,
         "path" : "/Users/alice/Library/Thing", "other" : "/Users/bob/x", "note": "alice was here", "aliceX": 1}
        """
        let clean = CrashReportSanitizer.sanitize(ips, homeDirectory: "/Users/alice", userName: "alice")
        // Only whole-word matches: an identifier that merely contains the name is left alone.
        #expect(clean.contains("aliceX"))
        #expect(!clean.replacingOccurrences(of: "aliceX", with: "").contains("alice"))
        #expect(!clean.contains("bob"))
        #expect(!clean.contains("00000000"))
        #expect(!clean.contains("AAAAAAAA"))
        #expect(!clean.contains("12345678"))
        #expect(!clean.contains("501"))
        #expect(clean.contains("~/Library/Thing"))
        #expect(clean.contains("~\\/Applications"))
        #expect(clean.contains("\"crashReporterKey\" : \"<redacted>\""))
    }

    @Test func sanitizerTruncates() {
        let text = String(repeating: "x", count: 10_000)
        let clean = CrashReportSanitizer.sanitize(text, homeDirectory: "/Users/a", userName: "a", maxBytes: 1_000)
        #expect(clean.utf8.count < 1_100)
        #expect(clean.hasSuffix("[truncated]\n"))
    }
}

@Suite struct SessionTrackerTests {
    private let launch = Date(timeIntervalSince1970: 10_000)

    @Test func firstLaunchIsNeverACrash() {
        let verdict = SessionTracker.evaluate(previous: nil, reports: [CrashReportFile(url: URL(fileURLWithPath: "/x/Fenny-1.ips"), date: Date())])
        #expect(!verdict.previousSessionCrashed)
    }

    @Test func cleanExitWithoutReportsIsFine() {
        let verdict = SessionTracker.evaluate(previous: .init(running: false, launchedAt: launch), reports: [])
        #expect(!verdict.previousSessionCrashed)
    }

    @Test func missingCleanExitMarkerMeansCrash() {
        let verdict = SessionTracker.evaluate(previous: .init(running: true, launchedAt: launch), reports: [])
        #expect(verdict.previousSessionCrashed)
        #expect(verdict.newReports.isEmpty)
    }

    @Test func newReportMeansCrashOldOrOfferedDoNot() {
        let newer = CrashReportFile(url: URL(fileURLWithPath: "/x/Fenny-new.ips"), date: launch.addingTimeInterval(60))
        let older = CrashReportFile(url: URL(fileURLWithPath: "/x/Fenny-old.ips"), date: launch.addingTimeInterval(-60))
        var verdict = SessionTracker.evaluate(previous: .init(running: false, launchedAt: launch), reports: [newer, older])
        #expect(verdict.previousSessionCrashed)
        #expect(verdict.newReports == [newer])
        verdict = SessionTracker.evaluate(previous: .init(running: false, launchedAt: launch, offeredReports: ["Fenny-new.ips"]),
                                          reports: [newer])
        #expect(!verdict.previousSessionCrashed)
    }

    @Test func beginAndEndSessionRoundTrip() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = SessionTracker(fileURL: dir.appending(component: "session.json"))
        #expect(!tracker.beginSession(now: launch) { _ in [] }.previousSessionCrashed)
        // No endSession: the next launch sees a crash, exactly once.
        #expect(tracker.beginSession(now: launch.addingTimeInterval(100)) { _ in [] }.previousSessionCrashed)
        tracker.endSession()
        #expect(!tracker.beginSession(now: launch.addingTimeInterval(200)) { _ in [] }.previousSessionCrashed)
    }

    @Test func aReportIsOfferedOnlyOnce() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tracker = SessionTracker(fileURL: dir.appending(component: "session.json"))
        _ = tracker.beginSession(now: launch) { _ in [] }
        tracker.endSession()
        let report = CrashReportFile(url: URL(fileURLWithPath: "/x/Fenny-a.ips"), date: launch.addingTimeInterval(5))
        #expect(tracker.beginSession(now: launch.addingTimeInterval(10)) { _ in [report] }.newReports == [report])
        tracker.endSession()
        // Same file still on disk, its date even moved forward: not offered again.
        let touched = CrashReportFile(url: report.url, date: launch.addingTimeInterval(20))
        #expect(tracker.beginSession(now: launch.addingTimeInterval(30)) { _ in [touched] }.newReports.isEmpty)
    }
}

@Suite struct DiagnosticsReportTests {
    private var report: DiagnosticsReport {
        DiagnosticsReport(
            createdAt: Date(timeIntervalSince1970: 0), userDescription: "  Model download hangs  ",
            sections: [.init(title: "App", items: [.init("Version", "0.1.0 (1)")])],
            logLines: ["l1", "l2"],
            crashReports: [.init(fileName: "Fenny-1.ips", text: "{}")])
    }

    @Test func summaryListsEverything() {
        let text = report.summaryText()
        #expect(text.contains("Model download hangs"))
        #expect(text.contains("Version: 0.1.0 (1)"))
        #expect(text.contains("2 lines"))
        #expect(text.contains("Fenny-1.ips"))
    }

    @Test func writesAZip() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let zip = try report.writeZip(to: dir, summary: report.summaryText())
        #expect(zip.pathExtension == "zip")
        let data = try Data(contentsOf: zip)
        #expect(data.prefix(2) == Data("PK".utf8))
        // The staging folder is gone; only the zip stays.
        let contents = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(contents == [zip.lastPathComponent])
    }
}
