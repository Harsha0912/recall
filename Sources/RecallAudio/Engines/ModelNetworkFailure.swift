import FluidAudio
import Foundation

enum ModelNetworkFailure {
    static func matches(_ error: any Error) -> Bool {
        if let error = error as? URLError {
            return codes.contains(error.code)
        }
        switch error {
        case DownloadError.rateLimited, DownloadError.stalled:
            return true
        case DownloadError.downloadFailed(_, let underlying):
            let status = underlying as NSError
            return status.domain == "HTTP" && (500...599).contains(status.code)
        default:
            return false
        }
    }

    private static let codes: Set<URLError.Code> = [
        .timedOut, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost,
        .notConnectedToInternet, .dnsLookupFailed, .secureConnectionFailed, .resourceUnavailable,
    ]
}
