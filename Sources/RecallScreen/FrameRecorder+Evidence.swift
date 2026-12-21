import Foundation
import RecallStorage

extension FrameRecorder {
    nonisolated static func retraction(
        of result: Result<SavedSegment, any Error>,
        deferred: VideoSegment?,
        context: CaptureContext
    ) -> (@Sendable () throws -> Void)? {
        if case .success(let saved) = result {
            return { try retract(saved, context: context) }
        }
        guard let deferred else { return nil }
        return { try retract(deferred: deferred, context: context) }
    }

    nonisolated static func retract(deferred segment: VideoSegment, context: CaptureContext) throws
    {
        let files = try context.mediaFiles.store()
        let unlinked = Result { try PendingMediaRows.discard(segment.file, in: files) }
        let video = context.database.video
        func recovered() throws -> [VideoSegment] {
            try video.segments(from: segment.startedAt, to: segment.endedAt)
                .filter { $0.file == segment.file }
        }
        do {
            try context.database.inTransaction {
                for row in try recovered() {
                    guard let id = row.id else { continue }
                    _ = try video.deleteSegment(id: id, matchingFile: row.file)
                }
            }
        } catch {
            guard BusyRetry.isBusy(error), try recovered().isEmpty else { throw error }
        }
        try unlinked.get()
    }

    nonisolated static func retract(_ saved: SavedSegment, context: CaptureContext) throws {
        let database = context.database
        let (start, end, matches): (Date, Date, (VideoSegment) -> Bool) =
            switch saved {
            case .shareable(let segment, _):
                (segment.startedAt, segment.endedAt, { $0.file == segment.file })
            case .localOnly(let movie):
                (
                    movie.startedAt, movie.endedAt,
                    { CoverageFiles.localPath(forWitness: $0.file) == movie.file }
                )
            }
        for row in try database.video.segments(from: start, to: end) where matches(row) {
            guard let id = row.id else { continue }
            _ = try database.inTransaction {
                try database.video.deleteSegment(id: id, matchingFile: row.file)
            }
        }
        if case .shareable(let segment, _) = saved {
            try context.mediaFiles.store().delete(segment.file)
        }
    }
}
