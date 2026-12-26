import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Observation

public enum PermissionKind: String, CaseIterable, Sendable, Codable {
    case microphone
    /// Needed to post ⌘V / typed text (CGEvent.post). Also satisfies the listen tap.
    case accessibility
    /// Needed by the listen-only CGEventTap for keyboard events (unless Accessibility is granted).
    case inputMonitoring

    public var title: String {
        switch self {
        case .microphone: "Микрофон"
        case .accessibility: "Универсальный доступ"
        case .inputMonitoring: "Мониторинг ввода"
        }
    }

    /// Deep link into System Settings → Privacy & Security.
    public var settingsURL: URL {
        let anchor = switch self {
        case .microphone: "Privacy_Microphone"
        case .accessibility: "Privacy_Accessibility"
        case .inputMonitoring: "Privacy_ListenEvent"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }
}

public enum PermissionStatus: Sendable, Equatable {
    case notDetermined
    case granted
    case denied

    public var isGranted: Bool { self == .granted }
}

/// Stateless permission checks and requests. All calls are safe without permissions granted;
/// `request*` may show the system prompt (only once per app signature).
public enum Permissions {
    /// Keyboard settings pane, where the user sets "Press 🌐 key to: Do Nothing" for the Fn trigger.
    public static let keyboardSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!

    public static func status(of kind: PermissionKind) -> PermissionStatus {
        switch kind {
        case .microphone: microphoneStatus()
        case .accessibility: AXIsProcessTrusted() ? .granted : .denied
        case .inputMonitoring: CGPreflightListenEventAccess() ? .granted : .denied
        }
    }

    public static func microphoneStatus() -> PermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .notDetermined: .notDetermined
        case .denied, .restricted: .denied
        @unknown default: .denied
        }
    }

    /// Shows the microphone prompt if not yet decided. Returns the final decision.
    public static func requestMicrophone() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    /// Opens the Accessibility prompt (system dialog pointing to Settings). Returns current state.
    @discardableResult
    public static func requestAccessibility() -> Bool {
        // Literal instead of kAXTrustedCheckOptionPrompt: the imported global is a `var` and not
        // concurrency-safe under Swift 6.
        let options = ["AXTrustedCheckOptionPrompt" as CFString: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Registers the app in the Input Monitoring list and prompts. Returns current state.
    @discardableResult
    public static func requestInputMonitoring() -> Bool {
        CGRequestListenEventAccess()
    }

    /// Whether we may post keyboard events (⌘V). True once Accessibility is granted.
    public static func canPostEvents() -> Bool {
        CGPreflightPostEventAccess()
    }

    @MainActor
    public static func openSystemSettings(for kind: PermissionKind) {
        NSWorkspace.shared.open(kind.settingsURL)
    }

    @MainActor
    public static func openKeyboardSettings() {
        NSWorkspace.shared.open(keyboardSettingsURL)
    }
}

/// Observable permission state for onboarding/settings. Poll while the screen is visible: TCC has
/// no change notifications, and the user flips switches in System Settings.
@Observable
@MainActor
public final class PermissionsModel {
    public private(set) var microphone: PermissionStatus = .notDetermined
    public private(set) var accessibility: PermissionStatus = .denied
    public private(set) var inputMonitoring: PermissionStatus = .denied

    private var timer: RepeatingTimer?
    private let statusProvider: @MainActor (PermissionKind) -> PermissionStatus

    public init(statusProvider: @escaping @MainActor (PermissionKind) -> PermissionStatus = { Permissions.status(of: $0) }) {
        self.statusProvider = statusProvider
        refresh()
    }

    public func status(of kind: PermissionKind) -> PermissionStatus {
        switch kind {
        case .microphone: microphone
        case .accessibility: accessibility
        case .inputMonitoring: inputMonitoring
        }
    }

    /// Everything dictation needs. Input Monitoring is implied by Accessibility for the listen tap.
    public var isReadyForDictation: Bool {
        microphone.isGranted && accessibility.isGranted
    }

    public var missing: [PermissionKind] {
        PermissionKind.allCases.filter { kind in
            if kind == .inputMonitoring, accessibility.isGranted { return false }
            return !status(of: kind).isGranted
        }
    }

    public func refresh() {
        microphone = statusProvider(.microphone)
        accessibility = statusProvider(.accessibility)
        inputMonitoring = statusProvider(.inputMonitoring)
    }

    public func startPolling(every interval: TimeInterval = 1.0) {
        stopPolling()
        refresh()
        timer = RepeatingTimer(interval: interval) { [weak self] in self?.refresh() }
    }

    public func stopPolling() {
        timer = nil
    }
}

/// Main-run-loop timer that invalidates itself when released, so MainActor owners need no deinit.
final class RepeatingTimer: @unchecked Sendable {
    private let timer: Timer

    init(interval: TimeInterval, tolerance: TimeInterval? = nil, _ fire: @escaping @MainActor () -> Void) {
        timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { fire() }
        }
        timer.tolerance = tolerance ?? interval / 4
        RunLoop.main.add(timer, forMode: .common)
    }

    deinit { timer.invalidate() }
}
