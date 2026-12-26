public enum DriveError: Error, Equatable, Sendable, CustomStringConvertible {
    case signedOut
    case accountChanged
    case noAccount
    case driveFull
    case copyRefused
    case http(status: Int)
    case notHTTP
    case incompleteListing
    case invalidFileID
    case noUploadAddress
    case uploadMismatch(name: String)
    case downloadMismatch(name: String)
    case badAddress(String)

    public var description: String {
        switch self {
        case .signedOut: "Google Drive needs you to sign in again."
        case .accountChanged: "The Google account changed, so Recall stopped."
        case .noAccount: "Google Drive did not say which account this is."
        case .driveFull: "Your Google Drive is full."
        case .copyRefused: "Google Drive refused to copy a file."
        case .http(let status): "Google Drive answered with HTTP \(status)."
        case .notHTTP: "Google Drive sent an answer that is not HTTP."
        case .incompleteListing: "Google Drive returned an incomplete file list. Try again later."
        case .invalidFileID: "Google Drive returned an invalid file ID."
        case .noUploadAddress: "Google Drive did not say where to send the upload."
        case .uploadMismatch(let name):
            "The copy of \(name) on Google Drive does not match the file on this Mac."
        case .downloadMismatch(let name):
            "The download of \(name) does not match the copy on Google Drive."
        case .badAddress(let path): "Could not build a Google Drive address for \(path)."
        }
    }
}
