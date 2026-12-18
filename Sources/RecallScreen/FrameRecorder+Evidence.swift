import Foundation
import RecallStorage

extension FrameRecorder {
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
