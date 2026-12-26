import Foundation
import FennyCore

/// Public web addresses shown in the app. nil = not published yet (the link is hidden).
/// Opening one is the user's browser, on their click — Fenny itself makes no request.
enum AppLinks {
    static let developerWebsite: URL? = URL(string: "https://dbabichev.com")
    static let productWebsite: URL? = URL(string: "https://fenny.app")
    static let sourceCode: URL? = URL(string: "https://github.com/dmitriybabichev/fenny-mac")
    /// Not linked from the app yet.
    static let privacyPolicy: URL? = URL(string: "https://fenny.app/privacy")

    /// Host of the update feed (Info.plist `SUFeedURL`, set from FENNY_UPDATE_FEED_URL in project.yml).
    static var updateHost: String {
        (Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String)
            .flatMap { URL(string: $0)?.host() } ?? "fenny.app"
    }

    // MARK: Support

    /// Where problem reports go (Settings › About › Support, «Сообщить о проблеме»).
    static let supportEmail = "support@fenny.app"

    /// Telegram support chat or bot. nil hides the Telegram button everywhere.
    static let supportTelegram: URL? = nil

    /// Shown next to the Telegram button: "@handle" taken from the t.me link.
    static var supportTelegramHandle: String? {
        guard let url = supportTelegram else { return nil }
        let handle = url.lastPathComponent
        return handle.isEmpty || handle == "/" ? url.absoluteString : "@" + handle
    }

    // MARK: Usage statistics

    /// Endpoint for the usage statistics (Info.plist `FennyTelemetryURL`, from FENNY_TELEMETRY_URL). Empty (builds
    /// from source) or a placeholder → nil → nothing is counted or sent. Format: docs/telemetry.md.
    static var telemetryEndpoint: URL? {
        TelemetryEndpoint.url(from: Bundle.main.object(forInfoDictionaryKey: "FennyTelemetryURL") as? String)
    }
}
