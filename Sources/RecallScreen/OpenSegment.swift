import Foundation

final class OpenSegment: @unchecked Sendable {
    let displayID: UInt32
    let startedAt: Date
    private let encoder: any VideoSegmentEncoder
    private let lock = NSLock()
    private var keptFrames: [KeptFrame] = []
    private var busy = false
    private var cancelRequested = false
    private var encoderDone = false

    init(startingWith frame: ScreenFrame, makeEncoder: MakeVideoEncoder = makeHEVCEncoder) throws {
        displayID = frame.displayID
        startedAt = frame.capturedAt
        encoder = try makeEncoder(frame.width, frame.height)
    }

    var frames: [KeptFrame] { lock.withLock { keptFrames } }

    var isCancelled: Bool { lock.withLock { cancelRequested } }

    func accepts(_ frame: ScreenFrame, maxDuration: TimeInterval) -> Bool {
        let offset = frame.capturedAt.timeIntervalSince(startedAt)
        return frame.width == encoder.width && frame.height == encoder.height
            && offset >= 0 && offset < maxDuration
    }

    func holdsFrames(in ranges: [ClosedRange<Date>]) -> Bool {
        frames.contains { frame in ranges.contains { $0.contains(frame.capturedAt) } }
    }

    @discardableResult
    func append(_ frame: ScreenFrame) async throws -> Bool {
        let offset = frame.capturedAt.timeIntervalSince(startedAt)
        guard offset >= 0, beginWork() else { return false }
        defer { endWork() }
        guard try await encoder.append(frame.pixelBuffer, at: offset) else { return false }
        return lock.withLock {
            guard !cancelRequested else { return false }
            keptFrames.append(
                KeptFrame(
                    capturedAt: frame.capturedAt,
                    offsetMilliseconds: Int(SegmentEncoder.presentationTime(offset).value)
                )
            )
            return true
        }
    }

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

public struct KeptFrame: Equatable, Sendable {
    public var capturedAt: Date
    public var offsetMilliseconds: Int

    public init(capturedAt: Date, offsetMilliseconds: Int) {
        self.capturedAt = capturedAt
        self.offsetMilliseconds = offsetMilliseconds
    }
}

public struct ClosedSegment: Sendable {
    public var displayID: UInt32
    public var startedAt: Date
    public var endedAt: Date
    public var width: Int
    public var height: Int
    public var movie: Data
    public var frames: [KeptFrame]
}
