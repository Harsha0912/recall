import CoreGraphics
import Foundation

final class FrameInbox: @unchecked Sendable {
    static let fewestFrames = 16

    let frames: AsyncStream<CheckedFrame>
    private let continuation: AsyncStream<CheckedFrame>.Continuation
    private let lock = NSLock()
    private var drops = 0
    private let ledger: FrameLedger?

    init(capacity: Int, ledger: FrameLedger? = nil) {
        self.ledger = ledger
        (frames, continuation) = AsyncStream.makeStream(
            of: CheckedFrame.self,
            bufferingPolicy: .bufferingNewest(max(1, capacity))
        )
    }

    static func capacity(maxFramesPerSecond: Double, displays: Int) -> Int {
        max(
            fewestFrames,
            HeldFrames.capacity(maxFramesPerSecond: maxFramesPerSecond, displays: displays)
        )
    }

    static func activeDisplays() -> Int {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success else { return 1 }
        return max(1, Int(count))
    }

    var dropped: Int { lock.withLock { drops } }

    func put(_ frame: CheckedFrame) {
        if case .dropped = continuation.yield(frame) {
            lock.withLock { drops += 1 }
            ledger?.dropped(.savingBehind)
        }
    }

    func finish() {
        continuation.finish()
    }
}
