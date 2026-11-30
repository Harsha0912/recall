import CoreVideo
import Foundation
import RecallCore

/// Anything that hands out pictures of the screen: ScreenCaptureKit in the
/// app, a synthetic screen in the spike, a fake in tests.
///
/// `FrameRecorder` only talks to this protocol, so everything after capture
/// (change detection, encoding, encryption, rows) is tested without the
/// Screen Recording permission.
public protocol FrameSource: AnyObject, Sendable {
    /// Starts capturing every display. `onFrame` gets each new picture,
    /// possibly on a background thread, in the order they were captured.
    /// `onStop` is called, with a reason, when capture stopped by itself
    /// (ScreenCaptureKit ended a stream, or the displays changed). The
    /// recorder then calls `stop()` and starts again.
    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws

    /// Stops capturing. No `onFrame` calls happen after this returns.
    func stop() async
}

/// What a frame source needs to know before it starts.
public struct FrameSourceSettings: Equatable, Sendable {
    /// 1.0 is the display's own pixel size, 0.5 is half the width and height.
    public var resolutionScale: Double
    /// The source may deliver frames faster; `FrameKeeper` enforces the cap.
    public var maxFramesPerSecond: Double
    /// Apps and private windows to leave out of the picture.
    public var exclusions: ExclusionList

    public init(resolutionScale: Double, maxFramesPerSecond: Double, exclusions: ExclusionList) {
        self.resolutionScale = resolutionScale
        self.maxFramesPerSecond = maxFramesPerSecond
        self.exclusions = exclusions
    }
}

/// One picture of one display.
///
/// The pixel buffer is `420v` (8-bit YUV, the format the HEVC encoder takes
/// without converting). Marked `@unchecked Sendable` because CoreVideo
/// buffers are not marked as sendable, and we never write to one after it
/// is handed out.
public struct ScreenFrame: @unchecked Sendable {
    public var pixelBuffer: CVPixelBuffer
    public var capturedAt: Date
    /// The display it came from (a `CGDirectDisplayID`).
    public var displayID: UInt32

    public init(pixelBuffer: CVPixelBuffer, capturedAt: Date, displayID: UInt32) {
        self.pixelBuffer = pixelBuffer
        self.capturedAt = capturedAt
        self.displayID = displayID
    }

    public var width: Int { CVPixelBufferGetWidth(pixelBuffer) }
    public var height: Int { CVPixelBufferGetHeight(pixelBuffer) }
}

/// Why a frame source could not start.
public enum FrameSourceError: Error, Equatable, CustomStringConvertible {
    /// Recall does not have the Screen Recording permission yet.
    case permissionMissing
    /// ScreenCaptureKit reported no displays.
    case noDisplays

    public var description: String {
        switch self {
        case .permissionMissing: "needs Screen Recording permission"
        case .noDisplays: "no displays found"
        }
    }
}
