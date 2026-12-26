// QA builds only (FENNY_QA): this harness transcribes any file, so the build users
// get must not contain it (scripts/check-debug-flags.sh).
#if FENNY_QA
import AVFoundation
import Foundation
import FennyAudio
import FennyCore

/// Debug/QA hook: `-FennyTranscribeFile /path/to.wav [-FennyLanguages es,en] [-FennyQuitAfter YES]`.
///
/// Runs the file (or every audio file in a directory) through the live in-app pipeline — the same
/// transcriber and cleaner the dictation controller uses — once the model is ready, and prints
/// raw/cleaned text with timings to stdout only (never to a log). Works without microphone/Accessibility/Input
/// Monitoring permissions, so the full ASR + cleanup path can be exercised on an unattended Mac.
@MainActor
enum TranscribeFileDebug {
    nonisolated static let pathKey = "FennyTranscribeFile"
    static let quitKey = "FennyQuitAfter"

    static var requestedPath: String? {
        guard let path = LaunchArguments.string(pathKey) else { return nil }
        return path
    }

    /// Starts the run if requested. Returns true when the launch is a transcribe-file run
    /// (the caller should then skip onboarding and other first-run UI).
    static func runIfRequested(backend: FennyBackend) -> Bool {
        guard let path = requestedPath else { return false }
        let quitAfter = LaunchArguments.bool(quitKey)
        guard let real = backend as? RealBackend else {
            DebugLog.line("ERROR: -FennyTranscribeFile needs the real backend (drop -FennyUseMock/-FennySnapshotDir).")
            if quitAfter { QARun.removeDefaults(); exit(2) }
            return true
        }
        // `-FennyLanguages es,en`: dictation languages for this run (default: the saved settings).
        let languages = LaunchArguments.string("FennyLanguages").map {
            $0.split(separator: ",").compactMap { DictationLanguage(rawValue: $0.trimmingCharacters(in: .whitespaces)) }
        }
        Task { @MainActor in
            let files = audioFiles(at: URL(fileURLWithPath: path))
            if files.isEmpty { DebugLog.line("ERROR: нет аудиофайлов по пути \(path)") }
            var ok = !files.isEmpty
            DebugLog.line("Fenny transcribe-file: \(files.count) file(s), waiting for the model…")
            for (index, file) in files.enumerated() {
                if index > 0 { DebugLog.line("---") }
                ok = await real.transcribeFileForDebug(at: file, languages: languages) && ok
            }
            // `-FennyMeasureReload YES`: what the idle unload frees and what the reload costs.
            if ok, LaunchArguments.bool("FennyMeasureReload") { await real.measureReloadForDebug() }
            if quitAfter { QARun.removeDefaults(); exit(ok ? 0 : 1) }
        }
        return true
    }

    private static let extensions: Set<String> = ["wav", "m4a", "mp3", "aiff", "aif", "caf", "flac", "mp4"]

    private static func audioFiles(at url: URL) -> [URL] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return [] }
        guard isDirectory.boolValue else { return [url] }
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        return items
            .filter { extensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

/// Physical memory footprint of this process (what Activity Monitor shows as "Memory").
enum DebugMemory {
    static var footprintMB: Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }
}

/// Prints to stdout only (flushed, so pipes see it immediately). Never to the unified log, NSLog or `FennyLog`:
/// these lines carry recognised text and file paths.
enum DebugLog {
    static func line(_ text: String) {
        print(text)
        fflush(stdout)
    }
}

/// Reads any AVFoundation-readable audio file into the shared 16 kHz mono Float32 buffer,
/// streaming through `AudioResampler` (the same converter the microphone path uses).
enum DebugAudioFile {
    enum LoadError: Error, CustomStringConvertible {
        case cannotAllocate
        var description: String { "Не удалось выделить аудиобуфер." }
    }

    static func load(_ url: URL) throws -> FennyCore.AudioBuffer {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let resampler = try AudioResampler(inputFormat: format)
        let chunk: AVAudioFrameCount = 32_768
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { throw LoadError.cannotAllocate }

        var samples: [Float] = []
        samples.reserveCapacity(Int(Double(file.length) * FennyCore.AudioBuffer.sampleRate / format.sampleRate) + 4_096)
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: chunk)
            if buffer.frameLength == 0 { break }
            samples.append(contentsOf: try resampler.convert(buffer))
        }
        samples.append(contentsOf: resampler.drain())
        return FennyCore.AudioBuffer(samples: samples)
    }
}
#endif
