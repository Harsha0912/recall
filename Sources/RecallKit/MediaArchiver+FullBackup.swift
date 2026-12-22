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
                if !isKnownToMatch(file, in: copies) { found.waiting += 1 }
            } else if (try? DriveFile.onlyCopy(of: file, in: copies)) == nil,
                !(copies.isEmpty && neverSent.contains(file))
            {
                found.missing += 1
            }
        }
        return found
    }

    private func isKnownToMatch(_ file: String, in copies: [DriveFile]) -> Bool {
        guard let copy = try? DriveFile.onlyCopy(of: file, in: copies),
            (try? matches(copy, file, checksContent: false)) == true,
            let url = try? mediaFolder.url(for: file),
            let saved = try? SavedChecksum.read(for: url)
        else { return false }
        return saved == copy.md5Checksum
    }

    public static func deleteRecordings(from drive: DriveClient) async throws {
        for file in try await drive.list() where !FullBackup.owns(file.name) {
            try await drive.delete(id: file.id)
        }
    }
}
