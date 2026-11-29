import Foundation

/// Decides which frames go into the video: only when the picture changed
/// enough, and never faster than the frame rate cap.
///
/// Each display is compared with the last frame *kept* for it, not the last
/// one seen. A slow drip of small changes, such as typing one word at a
/// time, then adds up until it crosses the threshold, while a blinking
/// cursor never does, because it only ever differs by the same one or two
/// blocks.
///
/// Like `ChangeDetector`, asking and remembering are two calls, so a frame
/// that the privacy check drops does not count as kept.
public struct FrameKeeper: Sendable {
    /// How many brightness steps (out of 255) a thumbnail block must move
    /// to count as changed. Below this is video noise and anti-aliasing.
    public static let defaultChangeLevel = 12
    /// The share of blocks that must change. 0.001 is 14 of the 14,400
    /// blocks: about one short line of text on a 14-inch screen. A blinking
    /// cursor changes one or two. See DECISIONS.md for how it was tuned.
    public static let defaultMinChangedFraction = 0.001

    public var maxFramesPerSecond: Double
    public var changeLevel: Int
    public var minChangedFraction: Double

    private var lastKept: [UInt32: (thumbnail: LumaThumbnail, at: Date)] = [:]

    public init(
        maxFramesPerSecond: Double,
        changeLevel: Int = defaultChangeLevel,
        minChangedFraction: Double = defaultMinChangedFraction
    ) {
        self.maxFramesPerSecond = maxFramesPerSecond
        self.changeLevel = changeLevel
        self.minChangedFraction = minChangedFraction
    }

    /// True when this frame should be kept: it is the display's first, or
    /// enough time has passed and enough of the picture changed.
    public func shouldKeep(_ thumbnail: LumaThumbnail, displayID: UInt32, at date: Date) -> Bool {
        guard let last = lastKept[displayID] else { return true }
        let minimumGap = 1 / maxFramesPerSecond
        // A tiny allowance, so frames that arrive exactly on the cap
        // (1.0 s apart, give or take clock jitter) are not skipped.
        guard date.timeIntervalSince(last.at) >= minimumGap - 0.01 else { return false }
        return (changedFraction(thumbnail, displayID: displayID) ?? 1) >= minChangedFraction
    }

    /// How much of the picture changed since the display's last kept frame,
    /// from 0 to 1. Nil before the display's first kept frame.
    public func changedFraction(_ thumbnail: LumaThumbnail, displayID: UInt32) -> Double? {
        lastKept[displayID].map {
            thumbnail.changedFraction(comparedTo: $0.thumbnail, level: changeLevel)
        }
    }

    /// Call after a frame went into the video.
    public mutating func markKept(_ thumbnail: LumaThumbnail, displayID: UInt32, at date: Date) {
        lastKept[displayID] = (thumbnail, date)
    }

    /// Forgets every display, so the next frame of each is kept. Used after
    /// a pause, because the new segment needs a first frame.
    public mutating func reset() {
        lastKept = [:]
    }
}
