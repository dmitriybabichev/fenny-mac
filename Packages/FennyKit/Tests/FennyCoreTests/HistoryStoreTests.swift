import Foundation
import Testing
@testable import FennyCore

@Suite struct HistoryStoreTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("fenny-tests-\(UUID().uuidString)")
    }

    private func record(_ n: Int) -> DictationRecord {
        DictationRecord(rawText: "raw \(n)", cleanedText: "clean \(n)", targetAppBundleID: "com.example.app", audioDuration: 1.5)
    }

    @MainActor @Test func addsNewestFirstAndPersists() {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(directory: dir)
        store.add(record(1))
        store.add(record(2))
        #expect(store.records.map(\.cleanedText) == ["clean 2", "clean 1"])

        let reloaded = HistoryStore(directory: dir)
        #expect(reloaded.records.map(\.id) == store.records.map(\.id))
        #expect(reloaded.records.map(\.cleanedText) == ["clean 2", "clean 1"])
        #expect(reloaded.records.first?.targetAppBundleID == "com.example.app")
        #expect(reloaded.records.first?.audioDuration == 1.5)
        let dateDrift = abs(reloaded.records[0].date.timeIntervalSince(store.records[0].date))
        #expect(dateDrift < 0.001, "dates keep millisecond precision")
    }

    @MainActor @Test func trimsToLimit() {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(directory: dir, limit: 3)
        for i in 1...5 { store.add(record(i)) }
        #expect(store.records.map(\.cleanedText) == ["clean 5", "clean 4", "clean 3"])
        #expect(HistoryStore(directory: dir, limit: 3).records.count == 3)
    }

    @MainActor @Test func clearRemovesRecordsAndFile() {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(directory: dir)
        store.add(record(1))
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
        store.clear()
        #expect(store.records.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(HistoryStore(directory: dir).records.isEmpty)
    }

    @MainActor @Test func disabledStoreIgnoresAdds() {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(directory: dir)
        store.isEnabled = false
        store.add(record(1))
        #expect(store.records.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @MainActor @Test func removeSingleRecord() {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(directory: dir)
        let r = record(1)
        store.add(r)
        store.add(record(2))
        store.remove(id: r.id)
        #expect(store.records.map(\.cleanedText) == ["clean 2"])
    }

    @MainActor @Test func historyFileIsOwnerOnly() throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(directory: dir)
        store.add(record(1))
        store.add(record(2)) // second write replaces an existing file
        let attrs = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        #expect((dirAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".tmp") }
        #expect(leftovers.isEmpty)
    }

    @MainActor @Test func turningHistoryOffDeletesWhatWasSaved() {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(directory: dir)
        store.add(record(1))
        store.isEnabled = false
        #expect(store.records.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(HistoryStore(directory: dir).records.isEmpty)
    }

    @MainActor @Test func legacyRecordsWithoutInsertedFlagDecode() throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Recent: a fixed date falls out of the default retention window as the calendar moves on.
        let date = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-3600))
        let legacy = """
        [{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","date":"\(date)","rawText":"a",
          "cleanedText":"A.","audioDuration":1,"transcriptionDuration":0.5,"cleaningDuration":0,"insertionDuration":0.1}]
        """
        try Data(legacy.utf8).write(to: dir.appendingPathComponent("history.json"))
        let store = HistoryStore(directory: dir)
        #expect(store.records.count == 1)
        #expect(store.records.first?.inserted == true)
        #expect(store.records.first?.cleanedText == "A.")
    }

    // MARK: Retention

    private func record(_ n: Int, ageHours: Double, now: Date) -> DictationRecord {
        DictationRecord(date: now.addingTimeInterval(-ageHours * 3600), rawText: "raw \(n)", cleanedText: "clean \(n)")
    }

    @Test func prunedDropsRecordsOlderThanRetention() {
        let now = Date()
        let records = [record(1, ageHours: 1, now: now), record(2, ageHours: 30, now: now),
                       record(3, ageHours: 47.9, now: now), record(4, ageHours: 49, now: now),
                       record(5, ageHours: 24 * 8, now: now)]
        func kept(_ r: HistoryRetention) -> [String] {
            HistoryStore.pruned(records, retention: r, limit: 200, now: now).map(\.cleanedText)
        }
        #expect(kept(.off).isEmpty)
        #expect(kept(.oneDay) == ["clean 1"])
        #expect(kept(.twoDays) == ["clean 1", "clean 2", "clean 3"])
        #expect(kept(.sevenDays) == ["clean 1", "clean 2", "clean 3", "clean 4"])
        #expect(kept(.thirtyDays).count == 5)
    }

    @Test func prunedKeepsLimitAndFutureDates() {
        let now = Date()
        let records = (0..<10).map { record($0, ageHours: Double($0) - 2, now: now) } // first two are "in the future"
        let kept = HistoryStore.pruned(records, retention: .oneDay, limit: 4, now: now)
        #expect(kept.map(\.cleanedText) == ["clean 0", "clean 1", "clean 2", "clean 3"])
    }

    @Test func defaultRetentionIsTwoDays() {
        #expect(HistoryRetention.default == .twoDays)
        #expect(HistoryRetention.twoDays.maxAge == 172_800)
        #expect(HistoryRetention.off.maxAge == nil)
    }

    @MainActor @Test func loadingPrunesExpiredRecordsOnDisk() {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        let store = HistoryStore(directory: dir, retention: .thirtyDays, now: now)
        store.add(record(1, ageHours: 72, now: now), now: now)
        store.add(record(2, ageHours: 1, now: now), now: now)
        #expect(store.records.count == 2)
        // Next launch with a 2-day window: the 3-day-old record is gone, also from the file.
        let reloaded = HistoryStore(directory: dir, retention: .twoDays, now: now)
        #expect(reloaded.records.map(\.cleanedText) == ["clean 2"])
        #expect(HistoryStore(directory: dir, retention: .thirtyDays, now: now).records.map(\.cleanedText) == ["clean 2"])
    }

    @MainActor @Test func pruneOnTimerAndAddDropsExpired() {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date()
        let store = HistoryStore(directory: dir, retention: .oneDay, now: start)
        store.add(record(1, ageHours: 0, now: start), now: start)
        #expect(store.prune(now: start.addingTimeInterval(3600)) == false)
        // A day and a bit later the record expires: prune removes it and the file with it.
        #expect(store.prune(now: start.addingTimeInterval(25 * 3600)) == true)
        #expect(store.records.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        // add() prunes too.
        let later = start.addingTimeInterval(30 * 3600)
        store.add(record(2, ageHours: 26, now: later), now: later) // already expired when added
        store.add(record(3, ageHours: 0, now: later), now: later)
        #expect(store.records.map(\.cleanedText) == ["clean 3"])
    }

    @MainActor @Test func shorteningRetentionPrunesAndOffDeletesEverything() {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        let store = HistoryStore(directory: dir, retention: .thirtyDays, now: now)
        store.add(record(1, ageHours: 24 * 5, now: now), now: now)
        store.add(record(2, ageHours: 1, now: now), now: now)
        store.retention = .twoDays
        #expect(store.records.map(\.cleanedText) == ["clean 2"])
        store.retention = .off
        #expect(store.records.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        store.add(record(3, ageHours: 0, now: now), now: now)
        #expect(store.records.isEmpty)
    }
}
