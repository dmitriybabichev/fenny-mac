import Foundation
import FennyCore

/// Facts about this Mac for problem reports and the usage statistics. Nothing here identifies
/// the person: no serial number, no host name, no hardware UUID.
enum SystemInfo {
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0"
    }

    static var appBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    /// "macOS 15.1 (24B83)"
    static var macOSVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let build = sysctlString("kern.osversion").map { " (\($0))" } ?? ""
        return "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)\(build)"
    }

    static var macOSMajor: Int { ProcessInfo.processInfo.operatingSystemVersion.majorVersion }

    /// "Mac14,2"
    static var modelIdentifier: String { sysctlString("hw.model") ?? "unknown" }

    /// "Apple M2 Pro"
    static var chip: String { sysctlString("machdep.cpu.brand_string") ?? "unknown" }

    static var chipFamily: String { TelemetryEnvironment.chipFamily(fromBrand: sysctlString("machdep.cpu.brand_string")) }

    static var memoryBytes: Int64 { Int64(ProcessInfo.processInfo.physicalMemory) }

    static func freeDiskSpace(at url: URL) -> Int64? {
        var probe = url
        // The models folder may not exist yet: ask about the nearest existing parent.
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe.deleteLastPathComponent()
        }
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// "ru" / "en": the language the UI is shown in.
    static var interfaceLanguage: String { Bundle.main.preferredLocalizations.first ?? "ru" }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
