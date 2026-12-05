import Foundation
import RecallStorage

public struct SegmentSaver: Sendable {
    public static let momentLinkAllowance = PendingMediaRows.momentLinkAllowance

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
        let frames = segment.frames.map {
            PendingFrame(capturedAt: $0.capturedAt, offsetMilliseconds: $0.offsetMilliseconds)
        }
        var pending: MediaRow?
        do {
            let row = VideoSegment(
                displayID: segment.displayID,
                file: path,
                startedAt: segment.startedAt,
                endedAt: segment.endedAt,
                bytes: try files.folder.url(for: path).fileSize(),
                width: segment.width,
                height: segment.height
            )
            pending = .video(row, frames: frames)
            return try busyRetry.run { try database.insertVideo(row, frames: frames) }
        } catch {
            if !BusyRetry.isBusy(error) {
                try? files.delete(path)
            } else if let pending {
                PendingMediaRows.keepOrRecordLoss(pending, in: files)
            }
            throw error
        }
    }
}

extension URL {
    func fileSize() throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return (attributes[.size] as? NSNumber)?.intValue ?? 0
    }
}
