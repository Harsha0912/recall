import Foundation
import RecallDrive
import RecallKit

extension AppDelegate {
    private static let sharedDriveSession = makeDriveSession()

    var driveSession: DriveSession? { Self.sharedDriveSession }

    private nonisolated static func makeDriveSession() -> DriveSession? {
        guard let client = GoogleClient.fromInfo(Bundle.main.infoDictionary) else { return nil }
        return DriveSession(client: client, vault: .keychain())
    }
}
