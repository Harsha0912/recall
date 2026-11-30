import CoreGraphics
import Foundation
import RecallCore
import RecallStorage

@testable import RecallScreen

/// Records a short made-up video through the real `FrameRecorder`: a white
/// screen with a black square that moves right in each frame. A few small
/// frames encode in well under a second on the hardware encoder.
enum SyntheticVideo {
    /// Saves one segment of `count` frames, `spacing` seconds apart, the
    /// first at `start`. Returns the frames' times.
    @discardableResult
    static func record(
        database: RecallDatabase,
        mediaFiles: LazyMediaFiles,
        dataDirectory: URL,
        start: Date,
        count: Int = 4,
        spacing: TimeInterval = 2,
        width: Int = 320,
        height: Int = 192
    ) async -> [Date] {
        let context = CaptureContext(
            config: RecallConfig(dataDirectory: dataDirectory),
            hardware: .heavy,
            database: database,
            mediaFiles: mediaFiles
        )
        let recorder = FrameRecorder(
            context: context,
            source: SilentFrameSource(),
            frontWindow: NoFrontWindowCheck()
        )
        var times: [Date] = []
        for index in 0..<count {
            let time = start.addingTimeInterval(Double(index) * spacing)
            let step = width / 6
            let frame = squareFrame(
                x: step / 4 + (index % 5) * step,
                side: height / 2,
                at: time,
                width: width,
                height: height
            )
            guard let frame else { continue }
            await recorder.handle(CheckedFrame(frame: frame, blockedBy: nil))
            times.append(time)
        }
        await recorder.saveOpenSegments(endingAt: start.addingTimeInterval(Double(count) * spacing))
        return times
    }

    private static func squareFrame(
        x: Int,
        side: Int,
        at time: Date,
        width: Int,
        height: Int
    ) -> ScreenFrame? {
        let buffer = PixelBuffers.make(width: width, height: height) { context in
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: x, y: height / 4, width: side, height: side))
        }
        return buffer.map { ScreenFrame(pixelBuffer: $0, capturedAt: time, displayID: 1) }
    }
}

/// A frame source that never sends anything; the test hands frames over.
private final class SilentFrameSource: FrameSource {
    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {}
    func stop() async {}
}
