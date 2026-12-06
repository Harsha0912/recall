import CoreVideo
import Foundation

final class HeldFrames: @unchecked Sendable {
    static let longestHold: TimeInterval = 10
    static let maxBytes = 256 * 1_024 * 1_024

    private let lock = NSLock()
    private var hold: FrameHold<ScreenFrame>

    init(maxFramesPerSecond: Double, displays: Int = 1) {
        hold = FrameHold(
            maxItems: Self.capacity(maxFramesPerSecond: maxFramesPerSecond, displays: displays),
            maxBytes: Self.maxBytes
        )
    }

    static func capacity(maxFramesPerSecond: Double, displays: Int) -> Int {
        let perDisplay = Int((longestHold * maxFramesPerSecond).rounded(.up)) + 1
        return perDisplay * max(1, displays)
    }

    var dropped: Int { lock.withLock { hold.dropped } }

    func add(_ frame: ScreenFrame) {
        guard let copy = PixelBuffers.copy(frame.pixelBuffer) else { return }
        let held = ScreenFrame(
            pixelBuffer: copy,
            capturedAt: frame.capturedAt,
            displayID: frame.displayID,
            heldAt: frame.heldAt
        )
        let bytes = CVPixelBufferGetDataSize(copy)
        lock.withLock { hold.add(held, capturedAt: frame.heldAt, bytes: bytes) }
    }

    func windowAppeared(at time: ContinuousClock.Instant) {
        lock.withLock { hold.windowAppeared(at: time) }
    }

    func surveyFinished(
        startedAt: ContinuousClock.Instant,
        appliedAt: ContinuousClock.Instant?,
        tightened: Bool
    ) -> [ScreenFrame] {
        lock.withLock {
            hold.surveyFinished(startedAt: startedAt, appliedAt: appliedAt, tightened: tightened)
        }
    }

    func dropAll() {
        lock.withLock { hold.dropAll() }
    }

    func reset() {
        lock.withLock { hold.reset() }
    }
}
