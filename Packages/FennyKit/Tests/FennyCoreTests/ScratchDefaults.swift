import Foundation

/// A throwaway `UserDefaults` suite for one test, kept out of ~/Library/Preferences.
///
/// A named suite (`fenny-tests-<UUID>`) leaves `~/Library/Preferences/<suite>.plist` behind even after
/// `removePersistentDomain` — cfprefsd writes the emptied domain back asynchronously — so every test
/// run leaked a few plists. An absolute path as the suite name makes CFPreferences keep the plist at
/// that path instead: here a private temp folder, deleted by `remove()`.
struct ScratchDefaults {
    let name: String
    let defaults: UserDefaults
    private let folder: URL

    init(prefix: String = "fenny-tests") {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        name = folder.appending(path: "defaults").path
        defaults = UserDefaults(suiteName: name)!
    }

    func remove() {
        defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: folder)
    }
}
