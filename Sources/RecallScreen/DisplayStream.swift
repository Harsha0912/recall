import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit
import OSLog

final class DisplayStream: NSObject, CapturedDisplay, SCStreamOutput, @unchecked Sendable {
    let displayID: UInt32
    private let stream: SCStream
    private let streamConfiguration: SCStreamConfiguration
    private let snapshotConfiguration: SCStreamConfiguration
    private let checkedWindowsConfiguration: SCStreamConfiguration?
    private let maxFramesPerSecond: Double
    private let steady: Bool
    private let stopWatcher: StreamStopWatcher
    private var onFrame: (@Sendable (ScreenFrame) -> Void)?
    private let queue = DispatchQueue(label: "io.github.harsha0912.recall.frames")
    private let lock = NSLock()
    private var filter: SCContentFilter
    private var filterGeneration = 0
    private let place: CGRect
    private var awaitsPicture = false
    private var cadence: SteadyCadence?
    private var timer: DispatchSourceTimer?
    private var fillTicket: (@Sendable (UInt32) -> FillTicket?)?

    init(
        display: SCDisplay,
        filter: SCContentFilter,
        settings: FrameSourceSettings,
        fillTicket: @escaping @Sendable (UInt32) -> FillTicket?,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) throws {
        displayID = display.displayID
        place = CGDisplayBounds(display.displayID)
        self.fillTicket = fillTicket
        self.onFrame = onFrame
        self.filter = filter
        let scale = Double(filter.pointPixelScale) * settings.resolutionScale
        let width = Int(Double(display.width) * scale)
        let height = Int(Double(display.height) * scale)
        streamConfiguration = Self.configuration(width: width, height: height, settings: settings)
        snapshotConfiguration = Self.configuration(width: width, height: height, settings: settings)
        checkedWindowsConfiguration = Self.checkedWindowsConfiguration(
            width: width,
            height: height,
            settings: settings
        )
        maxFramesPerSecond = settings.maxFramesPerSecond
        steady = settings.trial.steadySampling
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
        guard lock.withLock({ onFrame != nil }) else {
            try? await stream.stopCapture()
            throw CancellationError()
        }
        if steady { startSteady() }
    }

    func stop() async {
        let logger = Logger(subsystem: "io.github.harsha0912.recall", category: "visual")
        do {
            try stream.removeStreamOutput(self, type: .screen)
        } catch {
            logger.error("Could not detach the display output")
        }
        do {
            try await stream.stopCapture()
        } catch {
            logger.error("Could not confirm the display stream stopped")
        }
    }

    func rest(_ resting: Bool) async {
        guard lock.withLock({ onFrame != nil }) else { return }
        streamConfiguration.minimumFrameInterval = CMTime(
            seconds: Self.frameInterval(
                maxFramesPerSecond: maxFramesPerSecond,
                resting: resting,
                steady: steady
            ),
            preferredTimescale: 600
        )
        try? await stream.updateConfiguration(streamConfiguration)
    }

    static let restingFrameInterval: Double = 5

    static func frameInterval(
        maxFramesPerSecond: Double,
        resting: Bool,
        steady: Bool = false
    ) -> Double {
        let normal = 1 / maxFramesPerSecond
        return resting && !steady ? max(normal, restingFrameInterval) : normal
    }

    func update(_ filter: SCContentFilter) async -> Bool {
        guard
            lock.withLock({
                guard onFrame != nil else { return false }
                filterGeneration += 1
                return true
            })
        else { return false }
        do {
            try await stream.updateContentFilter(filter)
            lock.withLock {
                self.filter = filter
                filterGeneration += 1
            }
            return true
        } catch {
            return false
        }
    }

    func takeTicketDenial() -> Bool {
        lock.withLock { cadence?.takeDenial() ?? false }
    }

    func picture(ownWindow: Bool) {
        guard !steady else { return }
        let requestedAt = Date()
        lock.withLock {
            guard let ticket = fillTicket?(displayID),
                (ticket.ownWindow != nil) == ownWindow
            else { return }
            let generation = filterGeneration
            takeSnapshot(filter: filter, requestedAt: requestedAt, ticket: ticket) {
                [weak self] frame in
                guard let self, var frame, Self.snapshotFailure(frame) == nil else { return }
                frame.heldAt = .now
                let send = lock.withLock { filterGeneration == generation ? onFrame : nil }
                send?(frame)
            }
        }
    }

    func picture(showing filter: SCContentFilter, requestedAt: Date, ticket: FillTicket) {
        guard !steady, let configuration = checkedWindowsConfiguration else { return }
        lock.withLock {
            guard onFrame != nil, !awaitsPicture, CGDisplayBounds(displayID) == place else {
                return
            }
            awaitsPicture = true
            takeSnapshot(
                filter: filter,
                configuration: configuration,
                requestedAt: requestedAt,
                ticket: ticket
            ) { [weak self] frame in
                guard let self else { return }
                let send = lock.withLock {
                    awaitsPicture = false
                    return CGDisplayBounds(displayID) == place ? onFrame : nil
                }
                guard var frame, Self.snapshotFailure(frame) == nil else { return }
                frame.heldAt = .now
                send?(frame)
            }
        }
    }

    func steadyCounts() -> SteadyCounts? {
        lock.withLock { cadence?.report(at: .now) }
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        let heldAt = ContinuousClock.Instant.now
        guard type == .screen else { return }
        let status = Self.frameStatus(sampleBuffer)
        let pixelBuffer = status == .complete ? CMSampleBufferGetImageBuffer(sampleBuffer) : nil
        if steady {
            let reported = pixelBuffer == nil ? Self.steadyStatus(status) : .fresh
            lock.withLock { cadence?.streamReported(reported, at: heldAt) }
        }
        guard let pixelBuffer, let send = lock.withLock({ onFrame }) else { return }
        var frame = ScreenFrame(
            pixelBuffer: pixelBuffer,
            capturedAt: Date(),
            displayID: displayID,
            heldAt: heldAt
        )
        let drawnAt = Self.drawnAt(sampleBuffer, heldAt: heldAt)
        frame.drawnAt = drawnAt ?? heldAt - .seconds(5)
        frame.hasDrawnTime = drawnAt != nil
        send(frame)
    }

    private func startSteady() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let cadence = SteadyCadence(startedAt: .now)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.schedule(deadline: Self.deadline(cadence.due), leeway: .milliseconds(20))
        timer.resume()
        lock.withLock {
            guard onFrame != nil else {
                timer.cancel()
                return
            }
            self.cadence = cadence
            self.timer = timer
        }
    }

    func retire() {
        lock.withLock {
            onFrame = nil
            fillTicket = nil
            cadence = nil
            timer?.cancel()
            timer = nil
        }
    }

    private func tick() {
        let now = ContinuousClock.Instant.now
        let asleep = CGDisplayIsAsleep(displayID) != 0
        let requestedAt = Date()
        lock.withLock {
            guard var cadence else { return }
            let token = cadence.tick(at: now, displayAsleep: asleep, filter: filterGeneration)
            self.cadence = cadence
            timer?.schedule(deadline: Self.deadline(cadence.due), leeway: .milliseconds(20))
            guard let token else { return }
            guard let ticket = fillTicket?(displayID) else {
                cadence.withdraw(token)
                self.cadence = cadence
                return
            }
            snapshot(token: token, filter: filter, requestedAt: requestedAt, ticket: ticket)
        }
    }

    private func snapshot(
        token: Int,
        filter: SCContentFilter,
        requestedAt: Date,
        ticket: FillTicket
    ) {
        takeSnapshot(filter: filter, requestedAt: requestedAt, ticket: ticket) {
            [weak self] frame in
            self?.snapshotArrived(frame, token: token)
        }
    }

    private func takeSnapshot(
        filter: SCContentFilter,
        configuration: SCStreamConfiguration? = nil,
        requestedAt: Date,
        ticket: FillTicket,
        arrived: @escaping @Sendable (ScreenFrame?) -> Void
    ) {
        let displayID = displayID
        SCScreenshotManager.captureSampleBuffer(
            contentFilter: filter,
            configuration: configuration ?? snapshotConfiguration
        ) { [weak self] sampleBuffer, error in
            let pixelBuffer =
                error == nil ? sampleBuffer.flatMap(CMSampleBufferGetImageBuffer) : nil
            let frame = pixelBuffer.map {
                var frame = ScreenFrame(
                    pixelBuffer: $0,
                    capturedAt: requestedAt,
                    displayID: displayID,
                    origin: .snapshot
                )
                frame.fillTicket = ticket
                return frame
            }
            guard let self else { return }
            queue.async { arrived(frame) }
        }
    }

    private func snapshotArrived(_ snapshot: ScreenFrame?, token: Int) {
        let heldAt = ContinuousClock.Instant.now
        var frame = snapshot
        frame?.heldAt = heldAt
        let delivered = lock.withLock {
            guard var cadence else { return false }
            let delivered = cadence.snapshotFinished(
                token,
                at: heldAt,
                filter: filterGeneration,
                failure: Self.snapshotFailure(frame)
            )
            self.cadence = cadence
            return delivered
        }
        guard delivered, let frame, let send = lock.withLock({ onFrame }) else { return }
        send(frame)
    }

    static func snapshotFailure(_ frame: ScreenFrame?) -> SteadyCounts.Failure? {
        guard let frame else { return .error }
        return CVPixelBufferGetPixelFormatType(frame.pixelBuffer) == PixelFormat.screen
            ? nil : .format
    }

    private static func deadline(_ instant: ContinuousClock.Instant) -> DispatchTime {
        let wait = max(.zero, instant - .now)
        let nanoseconds =
            wait.components.seconds * 1_000_000_000
            + wait.components.attoseconds / 1_000_000_000
        return .now() + .nanoseconds(Int(nanoseconds))
    }

    private static func drawnAt(_ sampleBuffer: CMSampleBuffer, heldAt: ContinuousClock.Instant)
        -> ContinuousClock.Instant?
    {
        let shown = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let age = CMTimeSubtract(CMClockGetTime(CMClockGetHostTimeClock()), shown).seconds
        guard age.isFinite, age >= 0 else { return nil }
        return heldAt - .seconds(age)
    }

    private static func frameStatus(_ sampleBuffer: CMSampleBuffer) -> SCFrameStatus? {
        guard
            let attachments = CMSampleBufferGetSampleAttachmentsArray(
                sampleBuffer,
                createIfNecessary: false
            ) as? [[SCStreamFrameInfo: Any]],
            let rawStatus = attachments.first?[.status] as? Int
        else {
            return nil
        }
        return SCFrameStatus(rawValue: rawStatus)
    }

    static func steadyStatus(_ status: SCFrameStatus?) -> SteadyCadence.StreamStatus {
        switch status {
        case .idle: .idle
        case .blank: .blank
        case .suspended: .suspended
        case .stopped: .stopped
        default: .other
        }
    }

    static func checkedWindowsConfiguration(
        width: Int,
        height: Int,
        settings: FrameSourceSettings
    ) -> SCStreamConfiguration? {
        guard #available(macOS 14.2, *) else { return nil }
        let made = configuration(width: width, height: height, settings: settings)
        made.includeChildWindows = false
        return made
    }

    static func configuration(
        width: Int,
        height: Int,
        settings: FrameSourceSettings
    ) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = max(2, width / 2 * 2)
        configuration.height = max(2, height / 2 * 2)
        configuration.pixelFormat = PixelFormat.screen
        configuration.minimumFrameInterval = CMTime(
            seconds: frameInterval(maxFramesPerSecond: settings.maxFramesPerSecond, resting: false),
            preferredTimescale: 600
        )
        configuration.showsCursor = settings.trial.steadySampling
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
