import Foundation

/// A problem report the user sends by hand ("Сообщить о проблеме"). Built locally, shown in full
/// before anything leaves the Mac, and never contains audio, dictated text, history or vocabulary.
public struct DiagnosticsReport: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public var key: String
        public var value: String
        public init(_ key: String, _ value: String) {
            self.key = key
            self.value = value
        }
    }

    public struct Section: Sendable, Equatable {
        public var title: String
        public var items: [Item]
        public init(title: String, items: [Item]) {
            self.title = title
            self.items = items
        }
    }

    public struct CrashAttachment: Sendable, Equatable {
        public var fileName: String
        /// Already sanitized (`CrashReportSanitizer`).
        public var text: String
        public init(fileName: String, text: String) {
            self.fileName = fileName
            self.text = text
        }
    }

    public var createdAt: Date
    /// "What happened", typed by the user.
    public var userDescription: String
    public var sections: [Section]
    public var logLines: [String]
    public var crashReports: [CrashAttachment]

    public init(createdAt: Date = Date(), userDescription: String = "", sections: [Section],
                logLines: [String], crashReports: [CrashAttachment]) {
        self.createdAt = createdAt
        self.userDescription = userDescription
        self.sections = sections
        self.logLines = logLines
        self.crashReports = crashReports
    }

    /// `report.txt`: everything except the log and crash files, which go next to it.
    public func summaryText(descriptionTitle: String = "What happened", logTitle: String = "Log",
                            crashTitle: String = "Crash reports", noneText: String = "—") -> String {
        var out = "Fenny problem report · \(ISO8601DateFormatter().string(from: createdAt))\n\n"
        out += "## \(descriptionTitle)\n"
        let description = userDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        out += (description.isEmpty ? noneText : description) + "\n"
        for section in sections {
            out += "\n## \(section.title)\n"
            for item in section.items { out += "\(item.key): \(item.value)\n" }
        }
        out += "\n## \(logTitle)\n\(logLines.count) lines → fenny.log\n"
        out += "\n## \(crashTitle)\n"
        if crashReports.isEmpty {
            out += noneText + "\n"
        } else {
            for crash in crashReports { out += "\(crash.fileName)\n" }
        }
        return out
    }

    /// Writes `report.txt`, `fenny.log` and the crash files into a fresh folder and zips it.
    /// Returns the zip (`Fenny-report-<date>.zip` inside `directory`).
    public func writeZip(to directory: URL, summary: String) throws -> URL {
        let fm = FileManager.default
        let stamp = Self.fileStamp(createdAt)
        let folder = directory.appending(path: "Fenny-report-\(stamp)", directoryHint: .isDirectory)
        try? fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data(summary.utf8).write(to: folder.appending(component: "report.txt"))
        try Data((logLines.joined(separator: "\n") + "\n").utf8).write(to: folder.appending(component: "fenny.log"))
        for crash in crashReports {
            let name = crash.fileName.replacingOccurrences(of: "/", with: "_")
            try Data(crash.text.utf8).write(to: folder.appending(component: name))
        }
        let zip = directory.appending(component: "Fenny-report-\(stamp).zip")
        try? fm.removeItem(at: zip)
        try Self.zip(folder: folder, to: zip)
        try? fm.removeItem(at: folder)
        return zip
    }

    /// Zips a folder with Foundation only: a coordinated read "for uploading" hands back a zip.
    static func zip(folder: URL, to destination: URL) throws {
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: [.forUploading], error: &coordinationError) { zipped in
            do { try FileManager.default.copyItem(at: zipped, to: destination) } catch { copyError = error }
        }
        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
    }

    static func fileStamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f.string(from: date)
    }
}
