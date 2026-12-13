import CoreMedia
import Foundation
import ScreenCaptureKit

final class DisplayStream: NSObject, SCStreamOutput, @unchecked Sendable {
    let displayID: UInt32
    private let stream: SCStream
    private let streamConfiguration: SCStreamConfiguration
    private let maxFramesPerSecond: Double
    private let stopWatcher: StreamStopWatcher
    private let onFrame: @Sendable (ScreenFrame) -> Void
    private let queue = DispatchQueue(label: "io.github.harsha0912.recall.frames")

    init(
        display: SCDisplay,
        filter: SCContentFilter,
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) throws {
        displayID = display.displayID
        self.onFrame = onFrame
        streamConfiguration = Self.configuration(
            for: display,
            filter: filter,
            settings: settings
        )
        maxFramesPerSecond = settings.maxFramesPerSecond
        stopWatcher = StreamStopWatcher(displayID: display.displayID, onStop: onStop)
        stream = SCStream(
            filter: filter,
            configuration: streamConfiguration,
            delegate: stopWatcher
        )
        super.init()
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    }

    func start() async throws {
        try await stream.startCapture()
    }

    func stop() async {
        try? await stream.stopCapture()
    }

    func rest(_ resting: Bool) async {
        streamConfiguration.minimumFrameInterval = CMTime(
            seconds: Self.frameInterval(maxFramesPerSecond: maxFramesPerSecond, resting: resting),
            preferredTimescale: 600
        )
        try? await stream.updateConfiguration(streamConfiguration)
    }

    static let restingFrameInterval: Double = 5

    static func frameInterval(maxFramesPerSecond: Double, resting: Bool) -> Double {
        let normal = 1 / maxFramesPerSecond
        return resting ? max(normal, restingFrameInterval) : normal
    }

    func update(_ filter: SCContentFilter) async -> Bool {
        do {
            try await stream.updateContentFilter(filter)
            return true
        } catch {
            return false
        }
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        let heldAt = ContinuousClock.Instant.now
        guard type == .screen, Self.isCompleteFrame(sampleBuffer),
            let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
        else {
            return
        }
        onFrame(
            ScreenFrame(
                pixelBuffer: pixelBuffer,
                capturedAt: Date(),
                displayID: displayID,
                heldAt: heldAt
            )
        )
    }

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
            seconds: frameInterval(maxFramesPerSecond: settings.maxFramesPerSecond, resting: false),
            preferredTimescale: 600
        )
        configuration.showsCursor = false
        configuration.queueDepth = 4
        return configuration
    }
}

private final class StreamStopWatcher: NSObject, SCStreamDelegate, Sendable {
    let displayID: UInt32
    let onStop: @Sendable (String) -> Void

    init(displayID: UInt32, onStop: @escaping @Sendable (String) -> Void) {
        self.displayID = displayID
        self.onStop = onStop
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onStop("display \(displayID): \(error.localizedDescription)")
    }
}
