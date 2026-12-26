import AppKit
import FennyCore

/// Fenny opened straight from the «Install Fenny» window (or from Downloads): macOS runs such a copy
/// from a read-only, randomized location (App Translocation) — updates can't install, the login item
/// points at a disk image that goes away. Offer to copy it into /Applications and relaunch from there.
@MainActor
enum AppMover {
    /// True when the app is quitting to relaunch from /Applications (stop the launch).
    static func offerIfNeeded() -> Bool {
        let bundle = Bundle.main.bundleURL
        let translocated = bundle.path.contains("/AppTranslocation/")
        guard translocated || bundle.path.hasPrefix("/Volumes/") else { return false }
        let source = (translocated ? originalURL(of: bundle) : nil) ?? bundle
        let destination = URL(fileURLWithPath: "/Applications").appending(path: bundle.lastPathComponent)

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = String(localized: "Переместить Fenny в «Программы»?")
        alert.informativeText = String(localized: "Fenny открыт прямо из установщика. Чтобы он запускался сам и обновлялся, он должен лежать в папке «Программы».")
        alert.addButton(withTitle: String(localized: "Переместить"))
        alert.addButton(withTitle: String(localized: "Не сейчас"))
        guard alert.runModal() == .alertFirstButtonReturn else {
            FennyLog.shared.info("App mover: declined, running from a disk image")
            return false
        }

        do {
            try install(from: source, to: destination)
        } catch {
            FennyLog.shared.error("App mover: copy failed (\(ErrorCode.code(for: error)))")
            let failed = NSAlert()
            failed.messageText = String(localized: "Не получилось переместить Fenny")
            failed.informativeText = String(localized: "Перетащите Fenny в папку «Программы» сами и откройте его оттуда.")
            failed.runModal()
            return false
        }
        FennyLog.shared.info("App mover: copied to /Applications, relaunching")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: destination, configuration: configuration) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
        return true
    }

    private static func install(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            // An older Fenny already there (or a copy that is running): replace it, keep it in the Trash.
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            where app.bundleURL?.standardizedFileURL == destination.standardizedFileURL {
                app.terminate()
            }
            try fm.trashItem(at: destination, resultingItemURL: nil)
        }
        try fm.copyItem(at: source, to: destination)
        // Already checked by Gatekeeper (it is running); without this the copy would be translocated again.
        let xattr = Process()
        xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xattr.arguments = ["-dr", "com.apple.quarantine", destination.path]
        try? xattr.run()
        xattr.waitUntilExit()
    }

    /// Where the translocated bundle really is (the disk image), via Security's
    /// `SecTranslocateCreateOriginalPathForURL` — not in the public headers, looked up at runtime.
    private static func originalURL(of url: URL) -> URL? {
        typealias Fn = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
        guard let handle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY),
              let symbol = dlsym(handle, "SecTranslocateCreateOriginalPathForURL") else { return nil }
        let create = unsafeBitCast(symbol, to: Fn.self)
        guard let original = create(url as CFURL, nil)?.takeRetainedValue() as URL?,
              FileManager.default.fileExists(atPath: original.path) else { return nil }
        return original
    }
}
