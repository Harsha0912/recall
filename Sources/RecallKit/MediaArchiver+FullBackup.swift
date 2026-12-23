import Foundation
import RecallDrive

public struct RecordingsCount: Equatable, Sendable {
    public var waiting = 0
    public var missing = 0

    public init(waiting: Int = 0, missing: Int = 0) {
        self.waiting = waiting
        self.missing = missing
    }
}

extension MediaArchiver {
    public static func deleteRecordings(from drive: DriveClient) async throws {
        for file in try await drive.list() where !FullBackup.owns(file.name) {
            try await drive.delete(id: file.id)
        }
    }
}
