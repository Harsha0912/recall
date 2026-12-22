import Foundation
import RecallDrive
import RecallStorage

public struct RecordingsCount: Equatable, Sendable {
    public var waiting = 0
    public var missing = 0

    public init(waiting: Int = 0, missing: Int = 0) {
        self.waiting = waiting
        self.missing = missing
    }
}

extension MediaArchiver {
    public func count(in database: RecallDatabase, finishedBefore cutoff: Date) async throws
        -> RecordingsCount
    {
        let video = try database.video.segments(from: .distantPast, to: cutoff)
            .filter { $0.endedAt < cutoff }.map(\.file)
        let audio = try database.audioSegments.segments(from: .distantPast, to: cutoff)
            .filter { $0.endedAt < cutoff }.map(\.file)
        let neverSent = try database.video.filesWithoutFrames()
        let deleted = try DriveForgetList.loadPending(in: mediaFolder.dataDirectory)
        let stored = Dictionary(grouping: try await drive.list(), by: \.name)
        var found = RecordingsCount(waiting: PendingMediaRows.count(in: mediaFolder))
        for file in video + audio where !deleted.contains(file) {
            let copies = stored[file] ?? []
            if isOnThisMac(file) {
                if copyProblem(file, in: copies, checksContent: false) != nil { found.waiting += 1 }
            } else if copies.count != 1, !(copies.isEmpty && neverSent.contains(file)) {
                found.missing += 1
            }
        }
        return found
    }

    public static func deleteRecordings(from drive: DriveClient) async throws {
        for file in try await drive.list() where !FullBackup.owns(file.name) {
            try await drive.delete(id: file.id)
        }
    }
}
