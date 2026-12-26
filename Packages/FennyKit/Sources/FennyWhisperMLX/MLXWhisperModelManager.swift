import CryptoKit
import Foundation
import FennyCore

// Catalog, download, listing and deletion of mlx-community Whisper checkpoints. Downloading is the only
// network activity in FennyWhisperMLX, and it only ever fetches the files pinned in `catalog`: a fixed
// list of names at a fixed Hugging Face commit, each checked against its SHA-256 before it is moved
// into the model folder. Nothing from the server decides what is written where.

/// One file of a pinned checkpoint.
public struct MLXWhisperModelFile: Sendable, Equatable {
    /// Bare file name inside the model folder (no path separators).
    public var name: String
    public var size: Int64
    /// Lowercase hex SHA-256 of the file content.
    public var sha256: String
    /// Name of the file in the Hugging Face repo. The quantized mlx-community repos call the weights
    /// `model.safetensors`; locally every checkpoint keeps the one layout the loader reads
    /// (`weights.safetensors`), so this only affects the download URL.
    public var remoteName: String

    public init(name: String, size: Int64, sha256: String, remoteName: String? = nil) {
        self.name = name
        self.size = size
        self.sha256 = sha256
        self.remoteName = remoteName ?? name
    }
}

public struct MLXWhisperModelInfo: Sendable, Equatable, Identifiable {
    public var id: String
    /// Short Russian title for UI.
    public var title: String
    public var approximateSize: Int64
    public var notes: String
    /// Hugging Face commit the files are downloaded from (`resolve/<revision>/<file>`).
    public var revision: String
    /// Exactly the files the loader needs (`WhisperModel.load`), with their expected size and hash.
    public var files: [MLXWhisperModelFile]
}

public struct InstalledMLXWhisperModel: Sendable, Equatable, Identifiable {
    public var id: String
    public var directory: URL
    public var sizeOnDisk: Int64
}

public enum MLXWhisperModelError: LocalizedError {
    case notInstalled(String)
    case modelNotFound(String)
    case httpStatus(Int, URL)
    case invalidResponse(URL)
    case cancelled
    /// A downloaded file does not match the pinned size/SHA-256 (corrupted or tampered with).
    case integrityCheckFailed(String)
    /// Not enough free disk space for the download (bytes needed).
    case notEnoughSpace(Int64)
    /// A file name or model id that would point outside the models folder.
    case unsafePath(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled(let id): "Модель \(id) не загружена."
        case .modelNotFound(let id): "Модель \(id) не найдена на Hugging Face."
        case .httpStatus(let code, let url): "HTTP \(code) при загрузке \(url.lastPathComponent)."
        case .invalidResponse(let url): "Некорректный ответ сервера для \(url.absoluteString)."
        case .cancelled: "Загрузка отменена."
        case .integrityCheckFailed(let name): "Файл \(name) не прошёл проверку целостности."
        case .notEnoughSpace: "Недостаточно места на диске для модели."
        case .unsafePath(let path): "Недопустимый путь файла модели: \(path)."
        }
    }
}

/// Models live in `~/Library/Application Support/Fenny/Models/mlx-whisper/<org>/<name>/`.
public struct MLXWhisperModelManager: Sendable {
    /// Whisper large-v3-turbo with 8-bit affine weights (group size 64): same transcripts as fp16 on the
    /// bench, half the download and 0.9 GB of memory instead of 1.6 GB.
    public static let defaultModelID = "mlx-community/whisper-large-v3-turbo-8bit"
    /// The fp16 checkpoint Fenny shipped first. Still loadable (the app quantizes it in memory to the
    /// same 8-bit layout), kept in the catalog so existing installs keep working and can be deleted.
    public static let legacyFP16ModelID = "mlx-community/whisper-large-v3-turbo"
    public static let markerFileName = ".fenny-model.json"

    /// Pinned checkpoints. Hashes cross-checked against the Hugging Face API (`lfs.oid` for LFS files)
    /// and the file served at `revision`. `mlx-community/whisper-large-v3-mlx` is not offered: that repo
    /// ships only `weights.npz`, which `WhisperModel.load` does not read.
    public static let catalog: [MLXWhisperModelInfo] = [
        MLXWhisperModelInfo(
            id: defaultModelID,
            title: "Whisper Large v3 Turbo, 8 бит (рекомендуется)",
            approximateSize: 864_000_000,
            notes: "Лучшее качество для русского и смешанной речи; 8-битные веса, ~0,9 ГБ на диске и ~0,9 ГБ RAM.",
            revision: "62103fc276a35fdc76e318f314d8ff47987fba89",
            files: [
                MLXWhisperModelFile(name: "config.json", size: 341,
                                    sha256: "f79a081378ac52606707abdfdae4a9cc41410f47ffc2ad2cd582dc8cc8e29e6f"),
                MLXWhisperModelFile(name: "weights.safetensors", size: 863_659_156,
                                    sha256: "1dffa280543756dcdd5324250c811c2a1ba8654c363d7d0b1a5da2b1563629df",
                                    remoteName: "model.safetensors"),
            ]),
        MLXWhisperModelInfo(
            id: legacyFP16ModelID,
            title: "Whisper Large v3 Turbo, fp16",
            approximateSize: 1_614_000_000,
            notes: "Исходные веса fp16, ~1,6 ГБ на диске; качество то же, что у 8-битной версии.",
            revision: "a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb",
            files: [
                MLXWhisperModelFile(name: "config.json", size: 268,
                                    sha256: "b34fc29e4e11e0a25e812775dd67f4dd16fc2c8eb43d28ae25ff7d660ecb6379"),
                MLXWhisperModelFile(name: "weights.safetensors", size: 1_613_977_612,
                                    sha256: "951ed3fc1203e6a62467abb2144a96ce7eafca8fa77e3704fdb8635ff3e7f8a6"),
            ]),
    ]

    /// Files the loader needs; used for models outside the catalog (imports, QA folders).
    public static let requiredFileNames = ["config.json", "weights.safetensors"]

    public static func info(for modelID: String) -> MLXWhisperModelInfo? {
        catalog.first { $0.id == modelID }
    }

    public static var defaultRootDirectory: URL {
        FennyPaths.models.appending(path: "mlx-whisper", directoryHint: .isDirectory)
    }

    public let rootDirectory: URL
    public let endpoint: URL

    public init(rootDirectory: URL = MLXWhisperModelManager.defaultRootDirectory, endpoint: URL = URL(string: "https://huggingface.co")!) {
        self.rootDirectory = rootDirectory
        self.endpoint = endpoint
    }

    // MARK: Paths and state

    public func directory(for modelID: String) -> URL {
        var url = rootDirectory
        for component in modelID.split(separator: "/") { url.append(component: String(component)) }
        return url
    }

    /// Marker present and every required file there — with the pinned size for catalog models
    /// (cheap; the SHA-256 is checked once, when the file is downloaded).
    public func isInstalled(_ modelID: String) -> Bool {
        guard Self.isSafeModelID(modelID) else { return false }
        let dir = directory(for: modelID)
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.appending(component: Self.markerFileName).path) else { return false }
        if let info = Self.info(for: modelID) {
            return info.files.allSatisfy { Self.fileSize(dir.appending(component: $0.name)) == $0.size }
        }
        return Self.requiredFileNames.allSatisfy { fm.fileExists(atPath: dir.appending(component: $0).path) }
    }

    public func sizeOnDisk(_ modelID: String) -> Int64 { Self.directorySize(directory(for: modelID)) }

    public func installedModels() -> [InstalledMLXWhisperModel] {
        let fm = FileManager.default
        guard let orgs = try? fm.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil) else { return [] }
        var result: [InstalledMLXWhisperModel] = []
        for org in orgs where (try? org.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            guard let names = try? fm.contentsOfDirectory(at: org, includingPropertiesForKeys: nil) else { continue }
            for dir in names {
                let id = org.lastPathComponent + "/" + dir.lastPathComponent
                guard isInstalled(id) else { continue }
                result.append(InstalledMLXWhisperModel(id: id, directory: dir, sizeOnDisk: Self.directorySize(dir)))
            }
        }
        return result.sorted { $0.id < $1.id }
    }

    public func delete(_ modelID: String) throws {
        guard Self.isSafeModelID(modelID) else { throw MLXWhisperModelError.unsafePath(modelID) }
        let dir = directory(for: modelID)
        guard FileManager.default.fileExists(atPath: dir.path) else { throw MLXWhisperModelError.notInstalled(modelID) }
        try FileManager.default.removeItem(at: dir)
        let org = dir.deletingLastPathComponent()
        if let contents = try? FileManager.default.contentsOfDirectory(atPath: org.path), contents.isEmpty {
            try? FileManager.default.removeItem(at: org)
        }
    }

    /// Install from a local checkpoint directory without network access (APFS clone where possible).
    @discardableResult
    public func importSnapshot(from source: URL, as modelID: String) throws -> URL {
        guard Self.isSafeModelID(modelID) else { throw MLXWhisperModelError.unsafePath(modelID) }
        let fm = FileManager.default
        let target = directory(for: modelID)
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        var copied: [String] = []
        for name in Self.requiredFileNames where fm.fileExists(atPath: source.appending(component: name).path) {
            try fm.copyItem(at: source.appending(component: name).resolvingSymlinksInPath(), to: try Self.safeTarget(name, in: target))
            copied.append(name)
        }
        try writeMarker(to: target, id: modelID, revision: "local", files: copied.sorted(), extra: ["importedFrom": source.path])
        return target
    }

    // MARK: Download

    /// Downloads the pinned files of a catalog model from `resolve/<revision>/`. Each file lands under a
    /// temporary name, is checked against its pinned size and SHA-256, and only then is moved into
    /// place; the `.fenny-model.json` marker is written last. Files already present and intact are
    /// kept. Progress is 0...1. Calling it for an installed model is a no-op.
    @discardableResult
    public func download(_ modelID: String, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        guard let info = Self.info(for: modelID), Self.isSafeModelID(modelID) else {
            throw MLXWhisperModelError.modelNotFound(modelID)
        }
        let directory = directory(for: modelID)
        if isInstalled(modelID) { progress(1); return directory }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        var pending: [MLXWhisperModelFile] = []
        for file in info.files {
            let target = try Self.safeTarget(file.name, in: directory)
            if Self.fileSize(target) == file.size, (try? Self.sha256(of: target)) == file.sha256 { continue }
            pending.append(file)
        }
        let totalBytes = max(1, pending.reduce(0) { $0 + $1.size })
        if let free = Self.availableCapacity(at: directory), free < totalBytes + totalBytes / 20 {
            throw MLXWhisperModelError.notEnoughSpace(totalBytes)
        }

        var completedBytes: Int64 = 0
        progress(0)
        for file in pending {
            try Task.checkCancellation()
            let source = endpoint.appending(path: modelID).appending(path: "resolve")
                .appending(path: info.revision).appending(path: file.remoteName)
            let target = try Self.safeTarget(file.name, in: directory)
            let base = completedBytes
            try await FileDownloader.download(from: source, to: target, expected: file) { written in
                progress(min(1, Double(base + written) / Double(totalBytes)))
            }
            completedBytes += file.size
        }
        try writeMarker(to: directory, id: modelID, revision: info.revision, files: info.files.map(\.name),
                        extra: [:], hashes: Dictionary(uniqueKeysWithValues: info.files.map { ($0.name, $0.sha256) }))
        progress(1)
        return directory
    }

    private func writeMarker(to directory: URL, id: String, revision: String, files: [String], extra: [String: String],
                             hashes: [String: String] = [:]) throws {
        var marker: [String: Any] = [
            "id": id, "revision": revision,
            "downloadedAt": ISO8601DateFormatter().string(from: Date()),
            "files": files,
        ]
        if !hashes.isEmpty { marker["sha256"] = hashes }
        for (k, v) in extra { marker[k] = v }
        let data = try JSONSerialization.data(withJSONObject: marker, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: directory.appending(component: Self.markerFileName), options: .atomic)
    }

    // MARK: Path safety and integrity

    /// `org/name` with two plain components (no `.`/`..`, no empty parts, no backslashes).
    static func isSafeModelID(_ modelID: String) -> Bool {
        let parts = modelID.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { isSafeComponent(String($0)) }
    }

    static func isSafeComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\")
            && !name.contains("\0") && !name.hasPrefix(".")
    }

    /// `directory/name`, refusing anything that is not a bare file name or that resolves outside `directory`.
    static func safeTarget(_ name: String, in directory: URL) throws -> URL {
        guard isSafeComponent(name) else { throw MLXWhisperModelError.unsafePath(name) }
        // Build from the standardized folder and don't re-standardize the result: standardizing can
        // drop a `/private` prefix for paths that exist and keep it for ones that don't.
        let base = directory.standardizedFileURL
        let target = base.appending(component: name)
        guard target.deletingLastPathComponent().path == base.path else { throw MLXWhisperModelError.unsafePath(name) }
        return target
    }

    static func fileSize(_ url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return (attrs[.size] as? NSNumber)?.int64Value
    }

    /// Streaming SHA-256 (constant memory for multi-GB weights), lowercase hex.
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func availableCapacity(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    static func directorySize(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }
}

/// One URLSession download task with byte-level progress, bridged to async/await. The finished file
/// is moved to `<target>.download` next to the target, verified against the pinned size and SHA-256,
/// and only then renamed to `target`; on any failure the temporary file is removed.
private final class FileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let target: URL
    private let expected: MLXWhisperModelFile
    private let onProgress: @Sendable (Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var moveError: Error?
    private var lastReported: (bytes: Int64, time: TimeInterval) = (0, 0)
    private let lock = NSLock()

    private init(target: URL, expected: MLXWhisperModelFile, onProgress: @escaping @Sendable (Int64) -> Void) {
        self.target = target
        self.expected = expected
        self.onProgress = onProgress
    }

    static func download(from source: URL, to target: URL, expected: MLXWhisperModelFile,
                         onProgress: @escaping @Sendable (Int64) -> Void) async throws {
        let delegate = FileDownloader(target: target, expected: expected, onProgress: onProgress)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 6 * 60 * 60
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        // No OS/CFNetwork version in the User-Agent.
        config.httpAdditionalHeaders = ["User-Agent": "Fenny"]
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: source)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.lock.withLock { delegate.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        let continuation = lock.withLock {
            let c = self.continuation
            self.continuation = nil
            return c
        }
        continuation?.resume(with: result)
    }

    /// Throttled to ~10 updates/s (or every 1 %): URLSession reports every chunk, hundreds of times a second.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let now = ProcessInfo.processInfo.systemUptime
        let step = max(1, expected.size / 100)
        guard now - lastReported.time >= 0.1 || totalBytesWritten - lastReported.bytes >= step
                || totalBytesWritten >= expected.size else { return }
        lastReported = (totalBytesWritten, now)
        onProgress(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let fm = FileManager.default
        let partial = target.deletingLastPathComponent().appending(component: target.lastPathComponent + ".download")
        do {
            if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
                throw MLXWhisperModelError.httpStatus(http.statusCode, downloadTask.originalRequest?.url ?? target)
            }
            if fm.fileExists(atPath: partial.path) { try fm.removeItem(at: partial) }
            try fm.moveItem(at: location, to: partial)
            guard MLXWhisperModelManager.fileSize(partial) == expected.size,
                  try MLXWhisperModelManager.sha256(of: partial) == expected.sha256 else {
                throw MLXWhisperModelError.integrityCheckFailed(expected.name)
            }
            if fm.fileExists(atPath: target.path) {
                _ = try fm.replaceItemAt(target, withItemAt: partial)
            } else {
                try fm.moveItem(at: partial, to: target)
            }
        } catch {
            try? fm.removeItem(at: partial)
            moveError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            // A user cancel surfaces as CancellationError, so callers treat it as "no error to show".
            finish(.failure((error as? URLError)?.code == .cancelled ? CancellationError() : error))
        } else if let moveError {
            finish(.failure(moveError))
        } else {
            finish(.success(()))
        }
    }
}
