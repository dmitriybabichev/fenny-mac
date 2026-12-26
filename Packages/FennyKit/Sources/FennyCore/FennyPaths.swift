import Foundation

/// The product's identity.
public enum Product {
    public static let name = "Fenny"
    public static let officialBundleIdentifier = "app.fenny.mac"

    /// The running app's bundle id. Builds from source have their own (FENNY_BUNDLE_ID in project.yml), so their
    /// settings, permissions and data stay apart from the official app's. Tools and tests use the official one.
    public static let bundleIdentifier: String =
        Bundle.main.bundleURL.pathExtension == "app"
            ? Bundle.main.bundleIdentifier ?? officialBundleIdentifier : officialBundleIdentifier

    /// The folder name in Application Support and Logs.
    public static let folderName = folderName(for: bundleIdentifier)

    static func folderName(for bundleIdentifier: String) -> String {
        bundleIdentifier == officialBundleIdentifier ? name : "\(name) (\(bundleIdentifier))"
    }
}

/// Well-known on-disk locations. Stores take a directory URL so tests can redirect them.
public enum FennyPaths {
    /// ~/Library/Application Support.
    public static var applicationSupportBase: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
    }

    /// ~/Library/Application Support/Fenny (`Product.folderName`).
    public static var applicationSupport: URL {
        applicationSupportBase.appendingPathComponent(Product.folderName, isDirectory: true)
    }

    /// ~/Library/Application Support/Fenny/Models.
    public static var models: URL {
        applicationSupport.appendingPathComponent("Models", isDirectory: true)
    }
}

/// Minimal JSON file persistence shared by the stores. Dates are ISO-8601 with fractional seconds.
enum JSONFile {
    private static func formatter() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }

    static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let string = try decoder.singleValueContainer().decode(String.self)
            if let date = formatter().date(from: string) ?? ISO8601DateFormatter().date(from: string) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad date \(string)"))
        }
        return try? decoder.decode(type, from: data)
    }

    /// Writes atomically with owner-only permissions (file 0600, folder 0700): dictated text and the
    /// user's vocabulary are nobody else's business, even on a shared Mac.
    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(formatter().string(from: date))
        }
        let data = try encoder.encode(value)
        // Write to a private temp file first so the content never exists with default permissions.
        let temp = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: temp)
            } else {
                try fm.moveItem(at: temp, to: url)
            }
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
