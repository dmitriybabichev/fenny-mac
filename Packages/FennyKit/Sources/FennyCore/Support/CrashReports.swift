import Foundation

/// A macOS crash report (`.ips`) written for Fenny.
public struct CrashReportFile: Sendable, Equatable {
    public var url: URL
    public var date: Date
    public var fileName: String { url.lastPathComponent }

    public init(url: URL, date: Date) {
        self.url = url
        self.date = date
    }
}

/// Finds Fenny's crash reports. macOS writes them to `~/Library/Logs/DiagnosticReports`
/// (older ones move to `Retired/`) as `Fenny-YYYY-MM-DD-HHMMSS.ips`.
public enum CrashReportScanner {
    public static var defaultDirectories: [URL] {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library", directoryHint: .isDirectory)
        let reports = library.appending(path: "Logs/DiagnosticReports", directoryHint: .isDirectory)
        return [reports, reports.appending(path: "Retired", directoryHint: .isDirectory)]
    }

    /// `Fenny-…​.ips` (and the `Fenny_…` variant some macOS versions use), never another app's.
    public static func isFennyReport(_ fileName: String, appName: String = Product.name) -> Bool {
        guard fileName.hasSuffix(".ips") else { return false }
        return fileName.hasPrefix(appName + "-") || fileName.hasPrefix(appName + "_") || fileName.hasPrefix(appName + ".")
    }

    /// A build from source has the same executable name as the official app, so the file name isn't enough: the
    /// report's first line is a JSON header with the bundle id. Without one, it counts as the official app's.
    public static func belongs(_ url: URL, to bundleIdentifier: String = Product.bundleIdentifier) -> Bool {
        var reported: String?
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            let head = (try? handle.read(upToCount: 16 * 1024)) ?? Data()
            let header = head.prefix { $0 != UInt8(ascii: "\n") }
            reported = (try? JSONSerialization.jsonObject(with: header) as? [String: Any])?["bundleID"] as? String
        }
        return (reported ?? Product.officialBundleIdentifier) == bundleIdentifier
    }

    /// Newest first. `since`: only reports modified strictly after this moment.
    public static func find(in directories: [URL] = defaultDirectories, appName: String = Product.name,
                            bundleIdentifier: String = Product.bundleIdentifier,
                            since: Date? = nil, limit: Int = .max) -> [CrashReportFile] {
        let fm = FileManager.default
        var found: [CrashReportFile] = []
        for directory in directories {
            guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { continue }
            for name in names where isFennyReport(name, appName: appName) {
                let url = directory.appending(component: name)
                guard let date = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { continue }
                if let since, date <= since { continue }
                guard belongs(url, to: bundleIdentifier) else { continue }
                found.append(CrashReportFile(url: url, date: date))
            }
        }
        return Array(found.sorted { $0.date > $1.date }.prefix(limit))
    }
}

/// Removes what identifies the person or the Mac from a crash report before it leaves the Mac:
/// the home folder path, the account name, and the per-device identifiers macOS puts in `.ips`.
public enum CrashReportSanitizer {
    /// `.ips` keys whose values identify this Mac or this boot across reports.
    public static let identifyingKeys = [
        "deviceIdentifierForVendor", "crashReporterKey", "bootSessionUUID", "sleepWakeUUID",
        "userID", "coalitionID", "parentPid", "pid",
    ]

    public static func sanitize(_ text: String,
                                homeDirectory: String = NSHomeDirectory(),
                                userName: String = NSUserName(),
                                maxBytes: Int = 256 * 1024) -> String {
        var result = text
        for key in identifyingKeys {
            // "key" : "value"  or  "key" : 123
            let pattern = "(\"\(key)\"\\s*:\\s*)(\"[^\"]*\"|[0-9]+)"
            result = result.replacingOccurrences(of: pattern, with: "$1\"<redacted>\"", options: .regularExpression)
        }
        let home = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        if !home.isEmpty {
            result = result.replacingOccurrences(of: home, with: "~")
            // .ips escapes slashes in JSON strings.
            result = result.replacingOccurrences(of: home.replacingOccurrences(of: "/", with: "\\/"), with: "~")
        }
        // Any other /Users/<name> (another volume, a path macOS wrote differently).
        result = result.replacingOccurrences(of: "(/|\\\\/)Users(/|\\\\/)[^/\\\\\"\\s]+",
                                             with: "$1Users$2USER", options: .regularExpression)
        if userName.count >= 2 {
            let escaped = NSRegularExpression.escapedPattern(for: userName)
            result = result.replacingOccurrences(of: "(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_])",
                                                 with: "USER", options: [.regularExpression, .caseInsensitive])
        }
        if result.utf8.count > maxBytes {
            let prefix = String(decoding: Data(result.utf8).prefix(maxBytes), as: UTF8.self)
            result = prefix + "\n…[truncated]\n"
        }
        return result
    }
}

/// Remembers whether the previous run of Fenny ended cleanly, to offer a report after a crash.
///
/// Launch writes `running = true`; a normal quit (menu, logout, update, SIGTERM) writes `false`.
/// If the next launch still finds `true`, or a new `Fenny-*.ips` appeared since the last launch,
/// the previous session ended unexpectedly.
public struct SessionTracker: Sendable {
    public struct State: Codable, Sendable, Equatable {
        public var running: Bool
        public var launchedAt: Date
        /// Crash report files already offered to the user (each is offered at most once).
        public var offeredReports: [String]

        public init(running: Bool, launchedAt: Date, offeredReports: [String] = []) {
            self.running = running
            self.launchedAt = launchedAt
            self.offeredReports = offeredReports
        }
    }

    /// What the launch found out about the previous session.
    public struct Verdict: Sendable, Equatable {
        public var previousSessionCrashed: Bool
        /// New crash reports since the previous launch, newest first (may be empty after a
        /// kill without a report).
        public var newReports: [CrashReportFile]
    }

    public let fileURL: URL

    public init(fileURL: URL = FennyPaths.applicationSupport.appending(component: "session.json")) {
        self.fileURL = fileURL
    }

    public func load() -> State? { JSONFile.read(State.self, from: fileURL) }

    /// Pure decision, separated for tests.
    public static func evaluate(previous: State?, reports: [CrashReportFile]) -> Verdict {
        guard let previous else {
            // First launch with this feature: nothing to compare against.
            return Verdict(previousSessionCrashed: false, newReports: [])
        }
        let offered = Set(previous.offeredReports)
        let fresh = reports.filter { $0.date > previous.launchedAt && !offered.contains($0.fileName) }
        return Verdict(previousSessionCrashed: previous.running || !fresh.isEmpty, newReports: fresh)
    }

    /// Call once at launch: evaluates the previous session and marks this one as running.
    public func beginSession(now: Date = Date(), reports: (Date?) -> [CrashReportFile]) -> Verdict {
        let previous = load()
        let verdict = Self.evaluate(previous: previous, reports: reports(previous?.launchedAt))
        // Keep the list short: only names that could still show up in a scan.
        let offered = Array(((previous?.offeredReports ?? []) + verdict.newReports.map(\.fileName)).suffix(50))
        try? JSONFile.write(State(running: true, launchedAt: now, offeredReports: offered), to: fileURL)
        return verdict
    }

    /// Call on a normal quit.
    public func endSession() {
        guard var state = load() else { return }
        state.running = false
        try? JSONFile.write(state, to: fileURL)
    }
}
