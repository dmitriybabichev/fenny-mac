import AppKit
import Foundation
import os
import ServiceManagement
import FennyCore

/// Settings › About › «Удалить Fenny…»: removes Fenny and everything it left on this Mac, then quits.
///
/// Removed: Application Support/Fenny (models, history, vocabulary, statistics, telemetry queue,
/// session marker), Logs/Fenny, Fenny's crash reports in Logs/DiagnosticReports, Caches + HTTPStorages +
/// Saved Application State, the `app.fenny.mac` and `app.fenny.mac.sparkle` preference domains, the login item
/// and the TCC grants (microphone, Accessibility, Input Monitoring). Finally the app itself goes to the Trash.
///
/// Never runs in QA runs. Logs only states and counts — never paths (they carry the user name).
@MainActor
enum Uninstaller {
    /// Set once the uninstall started: quitting must not write anything back (session marker,
    /// "Quit" log line) into the folders that were just removed.
    private(set) static var inProgress = false

    /// After the log folder is gone, only the unified log (no file that would recreate the folder).
    private static let osLog = Logger(subsystem: Product.bundleIdentifier, category: "uninstall")

    private static let bundleIdentifiers = [Product.bundleIdentifier]
    private static let preferenceDomains = [Product.bundleIdentifier, Product.bundleIdentifier + ".sparkle"]

    private static var library: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library", directoryHint: .isDirectory)
    }

    // MARK: Size

    /// Disk space taken by the downloaded speech model(s), for the confirmation sheet.
    nonisolated static func modelsSize() async -> Int64 {
        directorySize(FennyPaths.models)
    }

    nonisolated private static func directorySize(_ url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    // MARK: Run

    /// Stops everything, removes Fenny's data, moves the app to the Trash and quits.
    static func run(backend: FennyBackend, isQARun: Bool) {
        guard !isQARun else {
            // Snapshots, the mock, and CLI runs must never touch the user's real data.
            FennyLog.shared.info("Uninstall skipped: QA run")
            return
        }
        guard !inProgress else { return }
        inProgress = true
        FennyLog.shared.info("Uninstall started")

        // 1. Stop recording, processing, downloads, hotkeys, timers.
        backend.willTerminate()
        TelemetryService.shared.setEnabled(false)
        for window in NSApp.windows {
            window.isRestorable = false
        }

        // 2. Login item.
        let loginItem = SMAppService.mainApp
        if loginItem.status != .notRegistered {
            do { try loginItem.unregister() } catch {
                FennyLog.shared.info("Uninstall: login item not removed, error \(ErrorCode.code(for: error))")
            }
        }

        // 3. Permissions (TCC).
        let tcc = bundleIdentifiers.map(resetPermissions)

        // 4. Files and folders, logs last so the summary line still lands somewhere until then.
        var failed = 0
        for url in dataLocations() { failed += remove(url) }
        FennyLog.shared.info("Uninstall: data removed (failures \(failed)), "
            + "tccutil exit \(tcc.map(String.init).joined(separator: "/"))")
        for url in logLocations() { failed += remove(url) }

        // 5. Preferences (after everything else that might still write a key).
        removePreferences()
        osLog.info("Uninstall: data removed, failures \(failed, privacy: .public)")

        // 6. The app itself.
        let app = Bundle.main.bundleURL
        guard canMoveToTrash(app) else {
            osLog.info("Uninstall: app not moved to Trash (not removable from where it runs)")
            finish(appLeftAt: app)
            return
        }
        NSWorkspace.shared.recycle([app]) { _, error in
            Task { @MainActor in
                if let error {
                    osLog.info("Uninstall: app not moved to Trash, error \(ErrorCode.code(for: error), privacy: .public)")
                    finish(appLeftAt: app)
                } else {
                    osLog.info("Uninstall: app moved to Trash")
                    finish(appLeftAt: nil)
                }
            }
        }
    }

    /// Called from `applicationWillTerminate`: AppKit may have written window frames or a key or two
    /// on the way out — sweep the preference domain and the log folder once more.
    static func finalSweep() {
        guard inProgress else { return }
        for url in logLocations() { _ = remove(url) }
        removePreferences()
    }

    private static func finish(appLeftAt app: URL?) {
        if let app {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = String(localized: "Данные Fenny удалены")
            let translocated = app.path.contains("/AppTranslocation/")
            alert.informativeText = translocated
                ? String(localized: "Fenny не смог переместить себя в Корзину: он запущен не из папки «Программы». Найдите Fenny там, куда вы его скачали, и перетащите в Корзину.")
                : String(localized: "Fenny не смог переместить себя в Корзину. Перетащите его туда сами — он находится здесь: \(app.path)")
            alert.addButton(withTitle: String(localized: "Готово"))
            if !translocated { alert.addButton(withTitle: String(localized: "Показать в Finder")) }
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertSecondButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([app])
            }
        }
        NSApp.terminate(nil)
    }

    // MARK: Files

    private static func dataLocations() -> [URL] {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? library.appending(path: "Application Support", directoryHint: .isDirectory)
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? library.appending(path: "Caches", directoryHint: .isDirectory)
        var urls = [FennyPaths.applicationSupport,
                    support.appending(path: Product.folderName, directoryHint: .isDirectory)]
        for id in bundleIdentifiers {
            urls.append(caches.appending(path: id, directoryHint: .isDirectory))
            urls.append(caches.appending(path: id + ".sparkle", directoryHint: .isDirectory))
            urls.append(library.appending(path: "HTTPStorages/\(id)", directoryHint: .isDirectory))
            urls.append(library.appending(path: "HTTPStorages/\(id).binarycookies"))
            urls.append(library.appending(path: "Saved Application State/\(id).savedState", directoryHint: .isDirectory))
        }
        return urls
    }

    private static func logLocations() -> [URL] {
        var urls = [library.appending(path: "Logs/\(Product.folderName)", directoryHint: .isDirectory)]
        // Fenny's own crash reports (macOS names them after the executable).
        let reports = library.appending(path: "Logs/DiagnosticReports", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: reports.path)) ?? []
        for name in names where name.hasPrefix(Product.name + "-")
            && (name.hasSuffix(".ips") || name.hasSuffix(".crash") || name.hasSuffix(".diag")) {
            let report = reports.appending(component: name)
            if CrashReportScanner.belongs(report) { urls.append(report) }
        }
        return urls
    }

    /// 0 when gone (or never there), 1 on failure.
    private static func remove(_ url: URL) -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return 0 }
        do {
            try fm.removeItem(at: url)
            return 0
        } catch {
            osLog.info("Uninstall: an item was not removed, error \(ErrorCode.code(for: error), privacy: .public)")
            return 1
        }
    }

    // MARK: Preferences

    /// Empties each domain through CFPreferences (so cfprefsd's cache agrees — no `killall cfprefsd`),
    /// then deletes the now-empty plist files.
    private static func removePreferences() {
        UserDefaults.standard.removePersistentDomain(forName: Product.bundleIdentifier)
        UserDefaults.standard.synchronize()
        let fm = FileManager.default
        let preferences = library.appending(path: "Preferences", directoryHint: .isDirectory)
        let byHost = preferences.appending(path: "ByHost", directoryHint: .isDirectory)
        let byHostFiles = (try? fm.contentsOfDirectory(atPath: byHost.path)) ?? []
        for domain in preferenceDomains {
            let name = domain as CFString
            for host in [kCFPreferencesAnyHost, kCFPreferencesCurrentHost] {
                if let keys = CFPreferencesCopyKeyList(name, kCFPreferencesCurrentUser, host) as? [String], !keys.isEmpty {
                    CFPreferencesSetMultiple(nil, keys as CFArray, name, kCFPreferencesCurrentUser, host)
                }
                CFPreferencesSynchronize(name, kCFPreferencesCurrentUser, host)
            }
            try? fm.removeItem(at: preferences.appending(component: domain + ".plist"))
            for file in byHostFiles where file.hasPrefix(domain + ".") && file.hasSuffix(".plist")
                && file.dropFirst(domain.count + 1).split(separator: ".").count == 2 {
                try? fm.removeItem(at: byHost.appending(component: file))
            }
        }
    }

    // MARK: Permissions

    /// `tccutil reset All <bundle id>`: microphone, Accessibility and Input Monitoring go back to
    /// "not asked". Returns the exit status (-1 if it could not start).
    private static func resetPermissions(_ bundleID: String) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "All", bundleID]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }

    // MARK: The app bundle

    /// Not from a translocated copy, a read-only volume (the DMG) or a folder this user can't change.
    private static func canMoveToTrash(_ app: URL) -> Bool {
        guard app.pathExtension == "app", !app.path.contains("/AppTranslocation/") else { return false }
        if (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true { return false }
        return FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
    }
}
