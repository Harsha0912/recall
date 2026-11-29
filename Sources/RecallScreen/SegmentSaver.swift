import Foundation
import RecallStorage

/// Saves a finished segment: encrypts the MP4 into the media folder, then
/// adds one `video_segments` row and one `frames` row per kept frame.
///
/// The file is written first and the rows second, in one transaction. If
/// the rows fail, the file is deleted again, so there is never a row
/// without a file or a file without rows.
public struct SegmentSaver: Sendable {
    /// A frame links to the text moment that started at most this long
    /// after it. Screen text is read every two seconds, so the moment that
    /// describes a frame is often saved a second or two after the pixels.
    public static let momentLinkAllowance: TimeInterval = 2

    private let database: RecallDatabase
    private let mediaFiles: LazyMediaFiles

    public init(database: RecallDatabase, mediaFiles: LazyMediaFiles) {
        self.database = database
        self.mediaFiles = mediaFiles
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
            return try database.inTransaction {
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
        } catch {
            try? files.delete(path)
            throw error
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
    /// The size of the file on disk, in bytes.
    func fileSize() throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return (attributes[.size] as? NSNumber)?.intValue ?? 0
    }
}
