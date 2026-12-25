import AVFoundation
import CoreGraphics
import ScreenCaptureKit

final class ScreenCaptureAudioSource: NSObject, SystemAudioSource, @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.github.harsha0912.recall.system-audio")
    private let lifecycle = AudioStreamLifecycle<ScreenCaptureAudioSource, SCShareableContent>()
    private let spare = AudioStreamLifecycle<ScreenCaptureAudioSource, SCShareableContent>()
    private let reportsDelivery: Bool

    init(reportsDelivery: Bool = false) {
        self.reportsDelivery = reportsDelivery
        super.init()
        if reportsDelivery { lifecycle.withLock { $0.tally = AudioDelivery() } }
    }

    var delivery: AudioDelivery? {
        guard reportsDelivery else { return nil }
        return lifecycle.withLock { $0.tally }
    }

    func permission() -> AudioPermission {
        CGPreflightScreenCaptureAccess() ? .granted : .missing("Screen Recording")
    }

    func listedApps(session: Int) async throws -> [ListedApp] {
        let request = try lifecycle.withLock { try $0.listings.register(session: session) }
        let content = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: false
        )
        try lifecycle.withLock {
            try $0.listings.publish(content, request: request, session: session)
        }
        return content.applications.map {
            ListedApp(processID: $0.processID, bundleID: $0.bundleIdentifier)
        }
    }

    func start(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        let (contentFilter, excluded) = try contentFilter(for: filter, session: session)
        let stream = SCStream(
            filter: contentFilter,
            configuration: Self.configuration,
            delegate: self
        )
        try await lifecycle.start(
            stream,
            driver: self,
            session: session,
            excluded: excluded,
            authorized: authorized,
            onSamples: onSamples,
            onStop: onStop
        )
    }

    func openSpare(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        let (contentFilter, excluded) = try contentFilter(for: filter, session: session)
        let stream = SCStream(
            filter: contentFilter,
            configuration: Self.configuration,
            delegate: self
        )
        try await spare.start(
            stream,
            driver: self,
            session: 0,
            excluded: excluded,
            authorized: authorized,
            onSamples: onSamples,
            onStop: onStop
        )
    }

    func switchToSpare(session: Int) -> Task<Void, Never>? {
        lifecycle.switchTo(spare, session: session, driver: self)
    }

    func closeSpare() async {
        await spare.close(driver: self)
    }

    func update(session: Int, filter: SystemAudioFilter) async throws {
        let (contentFilter, excluded) = try contentFilter(for: filter, session: session)
        let stream = try lifecycle.withLock { state throws -> SCStream in
            try state.listings.check(session: session)
            guard let stream = state.callbacks.stream else { throw CancellationError() }
            state.leftOut = [:]
            return stream
        }
        try await stream.updateContentFilter(contentFilter)
        lifecycle.withLock {
            if $0.callbacks.stream === stream { $0.leftOut = excluded }
        }
    }

    func leavesOut(_ app: ListedApp, session: Int) -> Bool {
        lifecycle.withLock {
            (try? $0.listings.check(session: session)) != nil
                && $0.leftOut[app.processID] == app.bundleID
        }
    }

    func stop(session: Int) async {
        await lifecycle.stop(session: session, driver: self)
    }

    private func contentFilter(
        for filter: SystemAudioFilter,
        session: Int
    ) throws -> (SCContentFilter, [Int32: String]) {
        let latest = try lifecycle.withLock {
            try $0.listings.check(session: session)
            return $0.listings.content
        }
        guard let content = latest, let display = content.displays.first else {
            throw AudioInputError.noDevice("display")
        }
        switch filter {
        case .hearingNothing:
            return (SCContentFilter(display: display, including: [], exceptingWindows: []), [:])
        case .only(let approved):
            let matches = content.applications.filter {
                $0.processID == approved.processID && $0.bundleIdentifier == approved.bundleID
            }
            guard matches.count == 1 else { throw CancellationError() }
            return (
                SCContentFilter(display: display, including: matches, exceptingWindows: []),
                Dictionary(
                    content.applications.filter { $0.processID != approved.processID }.map {
                        ($0.processID, $0.bundleIdentifier)
                    },
                    uniquingKeysWith: { first, _ in first }
                )
            )
        case .naming(let named):
            func isNamed(_ app: SCRunningApplication) -> Bool {
                named.contains(
                    ListedApp(processID: app.processID, bundleID: app.bundleIdentifier)
                )
            }
            return (
                SCContentFilter(
                    display: display,
                    including: content.applications.filter(isNamed),
                    exceptingWindows: []
                ),
                Dictionary(
                    content.applications.filter { !isNamed($0) }.map {
                        ($0.processID, $0.bundleIdentifier)
                    },
                    uniquingKeysWith: { first, _ in first }
                )
            )
        case .leavingOut(let excluded):
            let apps = content.applications.filter { excluded.contains($0.processID) }
            return (
                SCContentFilter(
                    display: display,
                    excludingApplications: apps,
                    exceptingWindows: []
                ),
                Dictionary(
                    apps.map { ($0.processID, $0.bundleIdentifier) },
                    uniquingKeysWith: { first, _ in first }
                )
            )
        }
    }

    static var configuration: SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = false
        configuration.sampleRate = AudioChunk.transcriptionSampleRate
        configuration.channelCount = 1
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        return configuration
    }
}

struct AudioSourceListings<Content> {
    private var current = 0
    private var latest = 0
    private(set) var content: Content?

    mutating func reset(to session: Int) -> Bool {
        guard session > current else { return false }
        current = session
        content = nil
        return true
    }

    func check(session: Int) throws {
        guard current == session, !Task.isCancelled else { throw CancellationError() }
    }

    mutating func register(session: Int) throws -> Int {
        try check(session: session)
        latest += 1
        return latest
    }

    mutating func publish(_ value: Content, request: Int, session: Int) throws {
        try check(session: session)
        guard request == latest else { throw CancellationError() }
        content = value
    }
}

struct AudioStreamCallbacks<Stream: AnyObject> {
    var stream: Stream?
    var onSamples: (@Sendable (AudioSamples) -> Void)?
    var onStop: (@Sendable (String) -> Void)?
    var resampler: AudioResampler?

    mutating func output(for stream: Stream, format: AVAudioFormat)
        -> (AudioResampler, @Sendable (AudioSamples) -> Void)?
    {
        guard self.stream === stream, let onSamples else { return nil }
        if resampler?.inputFormat != format {
            resampler = try? AudioResampler(from: format)
        }
        guard let resampler else { return nil }
        return (resampler, onSamples)
    }

    mutating func stopped(_ stream: Stream) -> (@Sendable (String) -> Void)? {
        guard self.stream === stream else { return nil }
        defer { self = Self() }
        return onStop
    }
}

extension ScreenCaptureAudioSource: AudioStreamDriver {
    typealias Stream = SCStream

    func add(_ type: SCStreamOutputType, to stream: SCStream) throws {
        try stream.addStreamOutput(self, type: type, sampleHandlerQueue: queue)
    }

    func remove(_ type: SCStreamOutputType, from stream: SCStream) throws {
        try stream.removeStreamOutput(self, type: type)
    }

    func startCapture(_ stream: SCStream, authorized: @Sendable () -> Bool) async throws {
        guard authorized(), !Task.isCancelled else { throw CancellationError() }
        try await stream.startCapture()
    }

    func stopCapture(_ stream: SCStream) async throws {
        try await stream.stopCapture()
    }
}

extension ScreenCaptureAudioSource: SCStreamOutput, SCStreamDelegate {
    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .audio else { return }
        let arrival: ContinuousClock.Instant? = reportsDelivery ? .now : nil
        var input: Double?
        var output: Int?
        defer {
            if let arrival {
                let pts = sampleBuffer.presentationTimeStamp.seconds
                lifecycle.withLock {
                    guard $0.callbacks.stream === stream else { return }
                    $0.tally?.record(at: arrival, pts: pts, input: input, output: output)
                }
            }
        }
        guard let buffer = sampleBuffer.pcmBuffer() else { return }
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        input = duration
        guard
            let (resampler, onSamples) = spare.withLock({
                $0.callbacks.output(for: stream, format: buffer.format)
            })
                ?? lifecycle.withLock({
                    $0.callbacks.output(for: stream, format: buffer.format)
                })
        else { return }
        guard let samples = resampler.convertedSamples(buffer) else { return }
        output = samples.count
        if !samples.isEmpty {
            var piece = AudioSamples(
                samples: samples,
                startedAt: Date() - duration,
                heardAt: .now - .seconds(duration)
            )
            let time = sampleBuffer.presentationTimeStamp
            let uptime = SuspendingClock.now
            piece.captured = CaptureTime(
                secondsAgo: time.isNumeric
                    ? CMTimeSubtract(CMClockGetTime(CMClockGetHostTimeClock()), time).seconds : nil,
                uptime: uptime
            )
            onSamples(piece)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let reason = "system audio stopped: \(error.localizedDescription)"
        spare.didStop(stream, driver: self, reason: reason)
        lifecycle.didStop(stream, driver: self, reason: reason)
    }
}

extension CMSampleBuffer {
    fileprivate func pcmBuffer() -> AVAudioPCMBuffer? {
        guard let description = formatDescription,
            var streamDescription = description.audioStreamBasicDescription,
            let format = AVAudioFormat(streamDescription: &streamDescription)
        else {
            return nil
        }
        let frames = AVAudioFrameCount(numSamples)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)
        else {
            return nil
        }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            self,
            at: 0,
            frameCount: Int32(frames),
            into: buffer.mutableAudioBufferList
        )
        return status == noErr ? buffer : nil
    }
}
