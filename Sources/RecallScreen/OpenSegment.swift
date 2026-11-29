import Foundation

/// The video segment of one display that is still being recorded.
///
/// It lives in memory until it is about five minutes long, the display
/// changes size, or recording stops. Then `finish` turns it into a
/// `ClosedSegment` for `SegmentSaver`.
///
/// Marked `@unchecked Sendable` because only `FrameRecorder` uses it, from
/// its own actor, one call at a time.
final class OpenSegment: @unchecked Sendable {
    let displayID: UInt32
    let startedAt: Date
    private let encoder: SegmentEncoder
    private(set) var frames: [KeptFrame] = []

    /// Starts a segment whose first frame is `frame`.
    init(startingWith frame: ScreenFrame) throws {
        displayID = frame.displayID
        startedAt = frame.capturedAt
        encoder = try SegmentEncoder(width: frame.width, height: frame.height)
    }

    /// True when `frame` belongs in this segment: same size, and less than
    /// `maxDuration` after the start.
    func accepts(_ frame: ScreenFrame, maxDuration: TimeInterval) -> Bool {
        frame.width == encoder.width && frame.height == encoder.height
            && frame.capturedAt.timeIntervalSince(startedAt) < maxDuration
    }

    /// Encodes `frame`. Returns false when the encoder dropped it.
    @discardableResult
    func append(_ frame: ScreenFrame) async throws -> Bool {
        let offset = frame.capturedAt.timeIntervalSince(startedAt)
        guard offset >= 0, try await encoder.append(frame.pixelBuffer, at: offset) else {
            return false
        }
        frames.append(
            KeptFrame(capturedAt: frame.capturedAt, offsetMilliseconds: Int(offset * 1_000))
        )
        return true
    }

    /// Finishes the video. The segment ends at `end`, or a moment after its
    /// last frame if `end` is earlier.
    func finish(at end: Date) async throws -> ClosedSegment {
        let lastFrame = frames.last?.capturedAt ?? startedAt
        let endedAt = max(end, lastFrame.addingTimeInterval(0.001))
        let movie = try await encoder.finish(at: endedAt.timeIntervalSince(startedAt))
        return ClosedSegment(
            displayID: displayID,
            startedAt: startedAt,
            endedAt: endedAt,
            width: encoder.width,
            height: encoder.height,
            movie: movie,
            frames: frames
        )
    }

    /// Throws the segment away without saving anything.
    func cancel() {
        encoder.cancel()
    }
}

/// A frame inside a segment, before it has a database row.
public struct KeptFrame: Equatable, Sendable {
    public var capturedAt: Date
    /// Milliseconds from the start of the segment.
    public var offsetMilliseconds: Int

    public init(capturedAt: Date, offsetMilliseconds: Int) {
        self.capturedAt = capturedAt
        self.offsetMilliseconds = offsetMilliseconds
    }
}

/// A finished segment: the plain MP4 in memory plus its frame list.
/// `SegmentSaver` encrypts it and adds the rows.
public struct ClosedSegment: Sendable {
    public var displayID: UInt32
    public var startedAt: Date
    public var endedAt: Date
    public var width: Int
    public var height: Int
    /// The plain MP4. Never written to disk unencrypted.
    public var movie: Data
    public var frames: [KeptFrame]
}
