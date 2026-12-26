import Foundation
import os

/// Fenny's own operational log: `~/Library/Logs/Fenny/fenny.log`, rotated to `fenny.1.log`.
///
/// Why a file and not only the unified log: `OSLogStore` can read back only the current process
/// (`.currentProcessIdentifier`); reading earlier sessions needs `.system` scope, which requires
/// admin rights. A problem report needs the lines from *before* the crash or the failed download.
///
/// Rule: never log dictated text, vocabulary, window titles or app names — only timings, states,
/// model ids and error codes. Every line also goes to the unified log (subsystem `app.fenny.mac`).
public final class FennyLog: @unchecked Sendable {
    public static let shared = FennyLog()

    /// ~/Library/Logs/Fenny.
    public static var defaultDirectory: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library", directoryHint: .isDirectory)
        return library.appending(path: "Logs/\(Product.folderName)", directoryHint: .isDirectory)
    }

    public static let fileName = "fenny.log"
    public static let rotatedFileName = "fenny.1.log"

    public let directory: URL
    /// The current file is rotated once it grows past this.
    public let maxBytes: Int
    public var fileURL: URL { directory.appending(component: Self.fileName) }
    public var rotatedFileURL: URL { directory.appending(component: Self.rotatedFileName) }

    private let lock = NSLock()
    private let osLog = Logger(subsystem: Product.bundleIdentifier, category: "app")
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    public init(directory: URL = FennyLog.defaultDirectory, maxBytes: Int = 512 * 1024) {
        self.directory = directory
        self.maxBytes = maxBytes
    }

    public func info(_ message: String) { write("INFO", message) }
    public func error(_ message: String) { write("ERROR", message) }

    private func write(_ level: String, _ message: String, date: Date = Date()) {
        if level == "ERROR" {
            osLog.error("\(message, privacy: .public)")
        } else {
            osLog.info("\(message, privacy: .public)")
        }
        // One line per entry, whatever the message contains.
        let flat = message.replacingOccurrences(of: "\n", with: " ⏎ ")
        lock.withLock {
            let line = "\(formatter.string(from: date)) \(level) \(flat)\n"
            append(Data(line.utf8))
        }
    }

    private func append(_ data: Data) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let path = fileURL.path
        if let size = (try? fm.attributesOfItem(atPath: path))?[.size] as? NSNumber, size.intValue + data.count > maxBytes {
            try? fm.removeItem(at: rotatedFileURL)
            try? fm.moveItem(at: fileURL, to: rotatedFileURL)
        }
        if !fm.fileExists(atPath: path) {
            fm.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    /// The last `count` lines across the rotated and the current file, oldest first.
    public func tail(_ count: Int = 300) -> [String] {
        lock.withLock {
            var lines: [String] = []
            for url in [rotatedFileURL, fileURL] {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                lines.append(contentsOf: text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init))
            }
            return Array(lines.suffix(count))
        }
    }

    /// Deletes both files (tests; "delete history and caches" leaves the log alone).
    public func clear() {
        lock.withLock {
            try? FileManager.default.removeItem(at: fileURL)
            try? FileManager.default.removeItem(at: rotatedFileURL)
        }
    }
}
