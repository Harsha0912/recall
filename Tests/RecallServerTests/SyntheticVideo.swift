import CoreGraphics
import Foundation
import RecallCore
import RecallStorage

@testable import RecallScreen

/// Records a short made-up video through the real `FrameRecorder`: a white
/// screen with a black square that moves right in each frame. A few small
/// frames encode in well under a second on the hardware encoder.
enum SyntheticVideo {
    static let width = 320
    static let height = 192

    /// Saves one segment of `count` frames, `spacing` seconds apart, the
    /// first at `start`. Returns the frames' times.
    @discardableResult
    static func record(
        database: RecallDatabase,
        mediaFiles: LazyMediaFiles,
        dataDirectory: URL,
        start: Date,
        count: Int = 4,
        spacing: TimeInterval = 2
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
            guard let frame = squareFrame(x: 20 + index * 60, at: time) else { continue }
            await recorder.handle(frame)
            times.append(time)
        }
        await recorder.saveOpenSegments(endingAt: start.addingTimeInterval(Double(count) * spacing))
        return times
    }

    private static func squareFrame(x: Int, at time: Date) -> ScreenFrame? {
        let buffer = PixelBuffers.make(width: width, height: height) { context in
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: x, y: 40, width: 96, height: 96))
        }
        return buffer.map { ScreenFrame(pixelBuffer: $0, capturedAt: time, displayID: 1) }
    }
}

/// A frame source that never sends anything; the test hands frames over.
private final class SilentFrameSource: FrameSource {
    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void
    ) async throws {}
    func stop() async {}
}
