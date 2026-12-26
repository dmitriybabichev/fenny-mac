import Foundation

/// Why a model download failed, in the terms the user can act on. The app turns each kind into a
/// message with «Повторить» and «Сообщить о проблеме».
public enum ModelDownloadFailure: Sendable, Equatable {
    /// The Mac is offline (no Wi-Fi, cable unplugged, network lost mid-download).
    case noNetwork
    /// Online, but the download server can't be reached (DNS, TLS, timeout, blocked by a network).
    case serverUnreachable
    /// The server answered with an error (HTTP status, or the model is gone). 0 = unknown status.
    case serverError(Int)
    /// A downloaded file didn't match its pinned checksum.
    case checksumMismatch
    /// Not enough free disk space; bytes needed if known (0 = unknown).
    case diskFull(Int64)
    /// Anything else; the code is `ErrorCode.code(for:)`-style, for the report.
    case other(String)

    /// nil for a user's cancel (not a failure).
    public static func classify(_ error: any Error) -> ModelDownloadFailure? {
        if error is CancellationError { return nil }
        if let e = error as? MLXWhisperModelError {
            switch e {
            case .cancelled: return nil
            case .httpStatus(let code, _): return .serverError(code)
            case .invalidResponse, .modelNotFound: return .serverError(0)
            case .integrityCheckFailed: return .checksumMismatch
            case .notEnoughSpace(let bytes): return .diskFull(bytes)
            case .notInstalled, .unsafePath: return .other("MLXWhisperModelError")
            }
        }
        if let url = error as? URLError {
            switch url.code {
            case .cancelled: return nil
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff,
                 .callIsActive:
                return .noNetwork
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .timedOut, .secureConnectionFailed,
                 .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                 .serverCertificateHasUnknownRoot, .clientCertificateRejected, .appTransportSecurityRequiresSecureConnection,
                 .cannotLoadFromNetwork:
                return .serverUnreachable
            case .badServerResponse, .zeroByteResource, .cannotDecodeRawData, .cannotParseResponse:
                return .serverError(0)
            case .cannotCreateFile, .cannotWriteToFile:
                return isOutOfSpace(url.userInfo[NSUnderlyingErrorKey] as? Error) ? .diskFull(0) : .other("URLError.\(url.code.rawValue)")
            default:
                return .other("URLError.\(url.code.rawValue)")
            }
        }
        if isOutOfSpace(error) { return .diskFull(0) }
        let ns = error as NSError
        return .other("\(ns.domain).\(ns.code)")
    }

    private static func isOutOfSpace(_ error: (any Error)?) -> Bool {
        guard let error else { return false }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileWriteOutOfSpaceError { return true }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOSPC) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { return isOutOfSpace(underlying) }
        return false
    }

    /// Short stable code for statistics and the report.
    public var code: String {
        switch self {
        case .noNetwork: "download.noNetwork"
        case .serverUnreachable: "download.serverUnreachable"
        case .serverError(let status): "download.serverError.\(status)"
        case .checksumMismatch: "download.checksumMismatch"
        case .diskFull: "download.diskFull"
        case .other(let code): "download.other.\(code)"
        }
    }
}
