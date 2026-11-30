import Foundation

/// The video segment of one display that is still being recorded.
///
/// It lives in memory until it is about five minutes long, the display
/// changes size, or recording stops. Then `finish` turns it into a
/// `ClosedSegment` for `SegmentSaver`.
///
/// `cancel` can come while an `append` or `finish` is waiting (a delete or
/// a pause arrives then). AVAssetWriter crashes if it is cancelled under a
/// running append, so the cancel waits until that call has returned, and
/// nothing is added after it. A lock guards that, because the encoder's
/// calls run off `FrameRecorder`'s actor.
final class OpenSegment: @unchecked Sendable {
    let displayID: UInt32
    let startedAt: Date
    private let encoder: any VideoSegmentEncoder
    private let lock = NSLock()
    private var keptFrames: [KeptFrame] = []
    /// True while an `append` or `finish` runs.
    private var busy = false
    /// `cancel` was called; nothing more may be added or finished.
    private var cancelRequested = false
    /// The encoder has really been cancelled or finished.
    private var encoderDone = false

    /// Starts a segment whose first frame is `frame`.
    init(startingWith frame: ScreenFrame, makeEncoder: MakeVideoEncoder = makeHEVCEncoder) throws {
        displayID = frame.displayID
        startedAt = frame.capturedAt
        encoder = try makeEncoder(frame.width, frame.height)
    }

    var frames: [KeptFrame] { lock.withLock { keptFrames } }

    /// True once `cancel` was called.
    var isCancelled: Bool { lock.withLock { cancelRequested } }

    /// True when `frame` belongs in this segment: same size, and less than
    /// `maxDuration` after the start.
    func accepts(_ frame: ScreenFrame, maxDuration: TimeInterval) -> Bool {
        frame.width == encoder.width && frame.height == encoder.height
            && frame.capturedAt.timeIntervalSince(startedAt) < maxDuration
    }

    /// Encodes `frame`. Returns false when the encoder dropped it or the
    /// segment was cancelled.
    @discardableResult
    func append(_ frame: ScreenFrame) async throws -> Bool {
        let offset = frame.capturedAt.timeIntervalSince(startedAt)
        guard offset >= 0, beginWork() else { return false }
        defer { endWork() }
        guard try await encoder.append(frame.pixelBuffer, at: offset) else { return false }
        return lock.withLock {
            guard !cancelRequested else { return false }
            keptFrames.append(
                KeptFrame(capturedAt: frame.capturedAt, offsetMilliseconds: Int(offset * 1_000))
            )
            return true
        }
    }

    /// Finishes the video. The segment ends at `end`, or a moment after its
    /// last frame if `end` is earlier. Throws `CancellationError` when the
    /// segment was cancelled before or during the finish.
    func finish(at end: Date) async throws -> ClosedSegment {
        guard beginWork() else { throw CancellationError() }
        defer { endWork() }
        let frames = self.frames
        let lastFrame = frames.last?.capturedAt ?? startedAt
        let endedAt = max(end, lastFrame.addingTimeInterval(0.001))
        let movie = try await encoder.finish(at: endedAt.timeIntervalSince(startedAt))
        try lock.withLock {
            encoderDone = true
            if cancelRequested { throw CancellationError() }
        }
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

    /// Throws the segment away without saving anything. If an append or a
    /// finish is running, the encoder is cancelled once it returns.
    func cancel() {
        lock.withLock {
            cancelRequested = true
            if !busy { cancelEncoderLocked() }
        }
    }

    private func beginWork() -> Bool {
        lock.withLock {
            guard !cancelRequested, !encoderDone else { return false }
            busy = true
            return true
        }
    }

    private func endWork() {
        lock.withLock {
            busy = false
            if cancelRequested { cancelEncoderLocked() }
        }
    }

    private func cancelEncoderLocked() {
        guard !encoderDone else { return }
        encoderDone = true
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
