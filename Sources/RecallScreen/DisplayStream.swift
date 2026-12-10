import CoreMedia
import Foundation
import ScreenCaptureKit

/// One ScreenCaptureKit stream for one display.
///
/// ScreenCaptureKit only sends a frame when something on the display
/// changed, and never faster than `minimumFrameInterval`, so a still screen
/// costs almost nothing. Frames arrive on a private queue and go straight
/// to `onFrame`.
final class DisplayStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let displayID: UInt32
    private let stream: SCStream
    private let onFrame: @Sendable (ScreenFrame) -> Void
    private let queue = DispatchQueue(label: "io.github.harsha0912.recall.frames")

    init(
        display: SCDisplay,
        filter: SCContentFilter,
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void
    ) throws {
        displayID = display.displayID
        self.onFrame = onFrame
        let configuration = Self.configuration(for: display, filter: filter, settings: settings)
        stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
        super.init()
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    }

    func start() async throws {
        try await stream.startCapture()
    }

    func stop() async {
        try? await stream.stopCapture()
    }

    /// Swaps in a new filter without restarting the stream. It returns
    /// right away; ScreenCaptureKit applies the filter on its own queue.
    func update(_ filter: SCContentFilter) {
        stream.updateContentFilter(filter) { _ in }
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .screen, Self.isCompleteFrame(sampleBuffer),
            let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
        else {
            return
        }
        onFrame(ScreenFrame(pixelBuffer: pixelBuffer, capturedAt: Date(), displayID: displayID))
    }

    /// ScreenCaptureKit also sends "idle" and "blank" buffers with no new
    /// picture. Only `complete` ones hold a new frame.
    private static func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard
            let attachments = CMSampleBufferGetSampleAttachmentsArray(
                sampleBuffer,
                createIfNecessary: false
            ) as? [[SCStreamFrameInfo: Any]],
            let rawStatus = attachments.first?[.status] as? Int,
            let status = SCFrameStatus(rawValue: rawStatus)
        else {
            return false
        }
        return status == .complete
    }

    /// The display's pixel size times `resolutionScale`, rounded down to even
    /// numbers because the YUV format and HEVC need them.
    private static func configuration(
        for display: SCDisplay,
        filter: SCContentFilter,
        settings: FrameSourceSettings
    ) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        let scale = Double(filter.pointPixelScale) * settings.resolutionScale
        configuration.width = max(2, Int(Double(display.width) * scale) / 2 * 2)
        configuration.height = max(2, Int(Double(display.height) * scale) / 2 * 2)
        configuration.pixelFormat = PixelFormat.screen
        configuration.minimumFrameInterval = CMTime(
            seconds: 1 / settings.maxFramesPerSecond,
            preferredTimescale: 600
        )
        // The pointer moving would count as a change on every frame.
        configuration.showsCursor = false
        configuration.queueDepth = 4
        return configuration
    }
}
