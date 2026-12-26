import Foundation
import RecallDrive

package enum BackupStop: String, Equatable, Sendable {
    case driveFull, signedOut, noConnection, otherAccount

    package init?(_ error: any Error) {
        switch error {
        case DriveError.driveFull, FullBackupError.driveNearlyFull: self = .driveFull
        case DriveError.signedOut: self = .signedOut
        case DriveError.accountChanged, FullBackupError.otherAccount: self = .otherAccount
        case is URLError: self = .noConnection
        default: return nil
        }
    }

    package var reason: String {
        switch self {
        case .driveFull: "your Google Drive doesn’t have enough room"
        case .signedOut: "you’re not signed in to Google"
        case .noConnection: "Recall can’t reach Google Drive"
        case .otherAccount: "you’re signed in to another Google account"
        }
    }

    package var menuReason: String {
        switch self {
        case .driveFull: "Not Enough Room on Google Drive"
        case .signedOut: "Not Signed In to Google"
        case .noConnection: "No Connection to Google Drive"
        case .otherAccount: "Other Google Account"
        }
    }

    package var isRetried: Bool { self == .driveFull || self == .noConnection }
}

extension FullBackup {
    @discardableResult
    package static func trySoon(
        after stops: Set<BackupStop>,
        in dataDirectory: URL
    ) throws -> Bool {
        guard let seen = try FullBackupState.load(in: dataDirectory),
            [seen.stop, seen.recordingsStop].contains(where: { $0.map(stops.contains) == true })
        else { return false }
        return try FullBackupState.change(in: dataDirectory) { state in
            if let stop = state?.recordingsStop, stops.contains(stop) {
                state?.recordingsStop = nil
                state?.recordingsProblem = nil
            }
            guard let stop = state?.stop, stops.contains(stop) else { return false }
            state?.failedAt = nil
            state?.failures = nil
            state?.problem = nil
            state?.problemIsRetried = nil
            state?.stop = nil
            return true
        }
    }
}
