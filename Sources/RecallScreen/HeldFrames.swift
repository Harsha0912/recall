import CoreVideo
import Foundation

final class HeldFrames: @unchecked Sendable {
    static let longestHold: TimeInterval = 10
    static let maxBytes = 256 * 1_024 * 1_024

    private let lock = NSLock()
    private var hold: FrameHold<ScreenFrame>
    private let ledger: FrameLedger

    init(maxFramesPerSecond: Double, displays: Int = 1, ledger: FrameLedger = FrameLedger()) {
        hold = FrameHold(
            maxItems: Self.capacity(maxFramesPerSecond: maxFramesPerSecond, displays: displays),
            maxBytes: Self.maxBytes
        )
        self.ledger = ledger
    }

    static func capacity(maxFramesPerSecond: Double, displays: Int) -> Int {
        let perDisplay = Int((longestHold * maxFramesPerSecond).rounded(.up)) + 1
        return perDisplay * max(1, displays)
    }

    var dropped: Int { lock.withLock { hold.dropped } }

    var count: Int { lock.withLock { hold.count } }

    func isReady(for displayID: UInt32, at time: ContinuousClock.Instant) -> Bool {
        lock.withLock {
            hold.accepts(from: time) && !hold.holds { $0.displayID == displayID }
        }
    }

    func accepts(from time: ContinuousClock.Instant, checkedFrom: ContinuousClock.Instant) -> Bool {
        lock.withLock { hold.accepts(from: time, checkedFrom: checkedFrom) }
    }

    @discardableResult
    func add(_ frame: ScreenFrame) -> Bool {
        guard let copy = PixelBuffers.copy(frame.pixelBuffer) else {
            ledger.dropped(.copyFailed)
            return false
        }
        var held = frame
        held.pixelBuffer = copy
        let bytes = CVPixelBufferGetDataSize(copy)
        let pixelsFrom = frame.fillTicket?.requestedAt
        let checkedFrom = frame.fillTicket?.wanted?.startedAt
        let kept = tracking {
            $0.add(
                held,
                capturedAt: frame.heldAt,
                pixelsFrom: pixelsFrom,
                checkedFrom: checkedFrom,
                bytes: bytes
            )
        }
        if kept { ledger.held() }
        return kept
    }

    func windowAppeared(at time: ContinuousClock.Instant) {
        tracking { $0.windowAppeared(at: time) }
    }

    func surveyFinished(
        startedAt: ContinuousClock.Instant,
        appliedAt: ContinuousClock.Instant?,
        tightened: Bool
    ) -> [ScreenFrame] {
        let released = tracking {
            $0.surveyFinished(startedAt: startedAt, appliedAt: appliedAt, tightened: tightened)
        }
        ledger.released(released.count)
        return released
    }

    func count(where isMatch: (ScreenFrame) -> Bool) -> Int {
        lock.withLock { hold.count(where: isMatch) }
    }

    func drop(because reason: FrameDrop, where isMatch: (ScreenFrame) -> Bool) {
        tracking { $0.drop(because: reason, where: isMatch) }
    }

    func dropAll(because reason: FrameDrop) {
        tracking { $0.dropAll(because: reason) }
    }

    func reset() {
        lock.withLock { hold.reset() }
    }

    private func tracking<Result>(_ work: (inout FrameHold<ScreenFrame>) -> Result) -> Result {
        let (result, drops) = lock.withLock {
            let before = hold.drops
            let result = work(&hold)
            let added = hold.drops.reduce(into: [FrameDrop: Int]()) {
                $0[$1.key] = $1.value - (before[$1.key] ?? 0)
            }
            return (result, added)
        }
        ledger.dropped(drops)
        return result
    }
}
