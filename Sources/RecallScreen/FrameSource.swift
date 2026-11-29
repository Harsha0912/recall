import Foundation
import RecallCore

/// A sketch for milestone 2's visual record. Nothing implements it yet.
///
/// `ScreenSnapshotProvider` stays the source of searchable text. A frame
/// source will sit beside it and hand out pixels: one ScreenCaptureKit stream
/// per display, keeping a frame only when the screen changed. Excluded apps
/// and private windows are removed from the stream by the capture filter,
/// before any pixel exists, instead of being blurred afterwards.
///
/// Design and open questions: https://github.com/Harsha0912/recall/issues/22
public protocol FrameSource {
    /// Starts capturing. `onFrame` is called for each kept frame, possibly on
    /// a background thread.
    func start(
        excluding exclusions: ExclusionList,
        onFrame: @escaping @Sendable (CapturedFrame) -> Void
    ) throws

    /// Stops capturing. No `onFrame` calls happen after this returns.
    func stop()
}

/// One kept frame of one display.
///
/// Only the time and the display for now. The pixels, and where they end up
/// in an encrypted video segment, arrive in milestone 2.
public struct CapturedFrame: Equatable, Sendable {
    public var capturedAt: Date
    /// The display the frame came from (a `CGDirectDisplayID`).
    public var displayID: UInt32

    public init(capturedAt: Date, displayID: UInt32) {
        self.capturedAt = capturedAt
        self.displayID = displayID
    }
}
