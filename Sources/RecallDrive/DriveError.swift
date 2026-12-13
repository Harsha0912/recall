public enum DriveError: Error, Equatable, Sendable, CustomStringConvertible {
    case signedOut
    case driveFull
    case http(status: Int)
    case notHTTP
    case noUploadAddress
    case uploadMismatch(name: String)
    case downloadMismatch(name: String)
    case badAddress(String)

    public var description: String {
        switch self {
        case .signedOut: "Google Drive needs you to sign in again."
        case .driveFull: "Your Google Drive is full."
        case .http(let status): "Google Drive answered with HTTP \(status)."
        case .notHTTP: "Google Drive sent an answer that is not HTTP."
        case .noUploadAddress: "Google Drive did not say where to send the upload."
        case .uploadMismatch(let name):
            "The copy of \(name) on Google Drive does not match the file on this Mac."
        case .downloadMismatch(let name):
            "The download of \(name) does not match the copy on Google Drive."
        case .badAddress(let path): "Could not build a Google Drive address for \(path)."
        }
    }
}
