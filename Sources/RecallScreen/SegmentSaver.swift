import Foundation
import RecallStorage

public struct SegmentSaver: Sendable {
    public static let momentLinkAllowance: TimeInterval = 2

    private let database: RecallDatabase
    private let mediaFiles: LazyMediaFiles
    private let busyRetry: BusyRetry

    public init(
        database: RecallDatabase,
        mediaFiles: LazyMediaFiles,
        busyRetry: BusyRetry = .standard
    ) {
        self.database = database
        self.mediaFiles = mediaFiles
        self.busyRetry = busyRetry
    }

    @discardableResult
    public func save(_ segment: ClosedSegment) throws -> VideoSegment {
        let files = try mediaFiles.store()
        let path = try files.write(
            segment.movie,
            kind: .video,
            startedAt: segment.startedAt,
            fileExtension: "mp4"
        )
        do {
            let bytes = try files.folder.url(for: path).fileSize()
            return try busyRetry.run { try insert(segment, path: path, bytes: bytes) }
        } catch {
            if !BusyRetry.isBusy(error) {
                try? files.delete(path)
            }
            throw error
        }
    }

    private func insert(_ segment: ClosedSegment, path: String, bytes: Int) throws -> VideoSegment {
        try database.inTransaction {
            let saved = try database.video.insertSegment(
                VideoSegment(
                    displayID: segment.displayID,
                    file: path,
                    startedAt: segment.startedAt,
                    endedAt: segment.endedAt,
                    bytes: bytes,
                    width: segment.width,
                    height: segment.height
                )
            )
            for frame in segment.frames {
                try saveFrame(frame, of: saved)
            }
            return saved
        }
    }

    private func saveFrame(_ frame: KeptFrame, of segment: VideoSegment) throws {
        guard let segmentID = segment.id else { return }
        let linkTime = frame.capturedAt.addingTimeInterval(Self.momentLinkAllowance)
        try database.video.insertFrame(
            FrameRecord(
                capturedAt: frame.capturedAt,
                displayID: segment.displayID,
                videoSegmentID: segmentID,
                offsetMilliseconds: frame.offsetMilliseconds,
                momentRowID: try database.moments.rowID(atOrBefore: linkTime)
            )
        )
    }
}

extension URL {
    func fileSize() throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return (attributes[.size] as? NSNumber)?.intValue ?? 0
    }
}
