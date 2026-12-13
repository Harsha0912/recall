import Foundation
import RecallDrive
import RecallStorage

public struct RetentionOutcome: Sendable {
    public var archive: ArchiveReport?
    public var retention: RetentionReport?

    public var summary: String {
        [archive?.summary, retention?.summary].compactMap { $0 }.joined(separator: " ")
    }

    public static func run(
        _ job: RetentionJob,
        drive session: DriveSession?,
        mediaFolder: MediaFolder,
        transport: any DriveTransport = SessionTransport(),
        now: Date = Date()
    ) async throws -> RetentionOutcome {
        guard let session, try await session.isSignedIn() else {
            return RetentionOutcome(archive: nil, retention: try job.run(now: now))
        }
        let drive = DriveClient(transport: transport) { try await session.accessToken() }
        let archiver = MediaArchiver(drive: drive, mediaFolder: mediaFolder)
        let result = try await archiver.runRetention(job, now: now)
        return RetentionOutcome(archive: result.archive, retention: result.retention)
    }
}
