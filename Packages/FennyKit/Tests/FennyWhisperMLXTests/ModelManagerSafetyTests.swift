import Foundation
import Testing
@testable import FennyWhisperMLX

@Suite struct ModelManagerSafetyTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("fenny-mlx-tests-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func rejectsTraversalAndSeparators() throws {
        let dir = temporaryDirectory()
        for bad in ["../evil.json", "..", ".", "", "sub/x.json", "/etc/passwd", "a\\b", ".hidden", "x\u{0}y"] {
            #expect(throws: MLXWhisperModelError.self) { _ = try MLXWhisperModelManager.safeTarget(bad, in: dir) }
        }
        let ok = try MLXWhisperModelManager.safeTarget("weights.safetensors", in: dir)
        #expect(ok.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path)
    }

    /// Temp folders live behind the /var → /private/var symlink; an existing folder must still work.
    @Test func acceptsPlainNamesInExistingSymlinkedFolders() throws {
        let dir = temporaryDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["config.json", "weights.safetensors"] {
            let target = try MLXWhisperModelManager.safeTarget(name, in: dir)
            #expect(target.lastPathComponent == name)
        }
        let viaPrivate = URL(fileURLWithPath: "/private" + dir.path, isDirectory: true)
        #expect(try MLXWhisperModelManager.safeTarget("config.json", in: viaPrivate).lastPathComponent == "config.json")
    }

    @Test func modelIDsMustBeTwoPlainComponents() {
        #expect(MLXWhisperModelManager.isSafeModelID("mlx-community/whisper-large-v3-turbo"))
        for bad in ["../x", "a/../b", "a", "a/b/c", "a//b", "/a/b", "a/.", "a/.."] {
            #expect(!MLXWhisperModelManager.isSafeModelID(bad), "\(bad)")
        }
        let manager = MLXWhisperModelManager(rootDirectory: temporaryDirectory())
        #expect(!manager.isInstalled("../../x"))
        #expect(throws: MLXWhisperModelError.self) { try manager.delete("a/../../b") }
    }

    @Test func catalogIsPinned() {
        for info in MLXWhisperModelManager.catalog {
            #expect(info.revision.count == 40 && info.revision.allSatisfy(\.isHexDigit), "\(info.id) revision is a commit hash")
            #expect(Set(info.files.map(\.name)) == Set(MLXWhisperModelManager.requiredFileNames))
            for file in info.files {
                #expect(MLXWhisperModelManager.isSafeComponent(file.name))
                #expect(MLXWhisperModelManager.isSafeComponent(file.remoteName))
                #expect(file.sha256.count == 64 && file.sha256.allSatisfy(\.isHexDigit))
                #expect(file.size > 0)
            }
        }
    }

    /// The app shows `models.first` as "the" speech model and quantizes the legacy fp16 checkpoint in
    /// memory, so both ids must stay in the catalog with the default first.
    @Test func catalogHasDefaultFirstAndLegacy() {
        let ids = MLXWhisperModelManager.catalog.map(\.id)
        #expect(ids.first == MLXWhisperModelManager.defaultModelID)
        #expect(ids.contains(MLXWhisperModelManager.legacyFP16ModelID))
        #expect(MLXWhisperModelManager.defaultModelID != MLXWhisperModelManager.legacyFP16ModelID)
        #expect(Set(ids).count == ids.count)
    }

    /// Quantized mlx-community repos name the weights `model.safetensors`; locally the loader reads
    /// `weights.safetensors` for every checkpoint.
    @Test func remoteNameDefaultsToLocalName() throws {
        let plain = MLXWhisperModelFile(name: "config.json", size: 1, sha256: String(repeating: "0", count: 64))
        #expect(plain.remoteName == "config.json")
        let def = try #require(MLXWhisperModelManager.info(for: MLXWhisperModelManager.defaultModelID))
        let weights = try #require(def.files.first { $0.name == "weights.safetensors" })
        #expect(weights.remoteName == "model.safetensors")
    }

    @Test func streamingSHA256() throws {
        let dir = temporaryDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(component: "f")
        try Data("abc".utf8).write(to: file)
        #expect(try MLXWhisperModelManager.sha256(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    /// An install is recognized by marker + files of the pinned size (no re-hash of 1.6 GB on every
    /// check), so an existing install — including one imported locally — stays valid.
    @Test func installCheckUsesPinnedSizes() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = MLXWhisperModelManager(rootDirectory: root)
        let info = try #require(MLXWhisperModelManager.catalog.first)
        let dir = manager.directory(for: info.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: dir.appending(component: MLXWhisperModelManager.markerFileName))
        for file in info.files {
            FileManager.default.createFile(atPath: dir.appending(component: file.name).path, contents: nil)
            try FileHandle(forWritingTo: dir.appending(component: file.name)).truncate(atOffset: UInt64(file.size))
        }
        #expect(manager.isInstalled(info.id))
        // A truncated (half-downloaded) weights file is not an install.
        let weights = try #require(info.files.first { $0.name == "weights.safetensors" })
        try FileHandle(forWritingTo: dir.appending(component: weights.name)).truncate(atOffset: UInt64(weights.size - 1))
        #expect(!manager.isInstalled(info.id))
    }

    @Test func downloadRefusesModelsOutsideTheCatalog() async {
        let manager = MLXWhisperModelManager(rootDirectory: temporaryDirectory(), endpoint: URL(string: "https://invalid.example")!)
        await #expect(throws: MLXWhisperModelError.self) { try await manager.download("someone/else") }
    }
}
