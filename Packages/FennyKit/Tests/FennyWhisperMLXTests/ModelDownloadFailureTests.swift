import Foundation
import Testing
@testable import FennyWhisperMLX

@Suite struct ModelDownloadFailureTests {
    @Test func classifiesNetworkErrors() {
        #expect(ModelDownloadFailure.classify(URLError(.notConnectedToInternet)) == .noNetwork)
        #expect(ModelDownloadFailure.classify(URLError(.networkConnectionLost)) == .noNetwork)
        #expect(ModelDownloadFailure.classify(URLError(.cannotFindHost)) == .serverUnreachable)
        #expect(ModelDownloadFailure.classify(URLError(.timedOut)) == .serverUnreachable)
        #expect(ModelDownloadFailure.classify(URLError(.secureConnectionFailed)) == .serverUnreachable)
    }

    @Test func classifiesManagerErrors() {
        let url = URL(string: "https://huggingface.co/x")!
        #expect(ModelDownloadFailure.classify(MLXWhisperModelError.httpStatus(403, url)) == .serverError(403))
        #expect(ModelDownloadFailure.classify(MLXWhisperModelError.invalidResponse(url)) == .serverError(0))
        #expect(ModelDownloadFailure.classify(MLXWhisperModelError.integrityCheckFailed("weights")) == .checksumMismatch)
        #expect(ModelDownloadFailure.classify(MLXWhisperModelError.notEnoughSpace(900)) == .diskFull(900))
    }

    @Test func diskFullFromTheFileSystem() {
        #expect(ModelDownloadFailure.classify(CocoaError(.fileWriteOutOfSpace)) == .diskFull(0))
        #expect(ModelDownloadFailure.classify(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))) == .diskFull(0))
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: 512,
                              userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        #expect(ModelDownloadFailure.classify(wrapped) == .diskFull(0))
    }

    @Test func cancelIsNotAFailure() {
        #expect(ModelDownloadFailure.classify(CancellationError()) == nil)
        #expect(ModelDownloadFailure.classify(URLError(.cancelled)) == nil)
        #expect(ModelDownloadFailure.classify(MLXWhisperModelError.cancelled) == nil)
    }

    @Test func codesAreStable() {
        #expect(ModelDownloadFailure.noNetwork.code == "download.noNetwork")
        #expect(ModelDownloadFailure.serverError(404).code == "download.serverError.404")
        #expect(ModelDownloadFailure.other("X.1").code == "download.other.X.1")
    }
}
