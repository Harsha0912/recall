import AVFoundation
import CoreGraphics
import ScreenCaptureKit

final class ScreenCaptureAudioSource: NSObject, SystemAudioSource, @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "io.github.harsha0912.recall.system-audio")
    private var callbacks = AudioStreamCallbacks<SCStream>()
    private var listings = AudioSourceListings<SCShareableContent>()
    private var leftOut: [Int32: String] = [:]

    private let reportsDelivery: Bool
    private var tally: AudioDelivery?

    init(reportsDelivery: Bool = false) {
        self.reportsDelivery = reportsDelivery
        if reportsDelivery { tally = AudioDelivery() }
        super.init()
    }

    var delivery: AudioDelivery? {
        guard reportsDelivery else { return nil }
        return lock.withLock { tally }
    }

    func permission() -> AudioPermission {
        CGPreflightScreenCaptureAccess() ? .granted : .missing("Screen Recording")
    }

    func listedApps(session: Int) async throws -> [ListedApp] {
        let request = try lock.withLock { try listings.register(session: session) }
        let content = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: false
        )
        try lock.withLock {
            try listings.publish(content, request: request, session: session)
        }
        return content.applications.map {
            ListedApp(processID: $0.processID, bundleID: $0.bundleIdentifier)
        }
    }

    func start(
        session: Int,
        filter: SystemAudioFilter,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        let (contentFilter, excluded) = try contentFilter(for: filter, session: session)
        let stream = SCStream(
            filter: contentFilter,
            configuration: Self.configuration,
            delegate: self
        )
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try lock.withLock {
            try listings.check(session: session)
            callbacks = AudioStreamCallbacks(stream: stream, onSamples: onSamples, onStop: onStop)
            tally?.begin(session: session, at: .now)
        }
        try await stream.startCapture()
        let current = lock.withLock {
            guard callbacks.stream === stream else { return false }
            leftOut = excluded
            return true
        }
        guard current else {
            try? await stream.stopCapture()
            throw CancellationError()
        }
    }

    func update(session: Int, filter: SystemAudioFilter) async throws {
        let (contentFilter, excluded) = try contentFilter(for: filter, session: session)
        let stream = try lock.withLock { () throws -> SCStream in
            try listings.check(session: session)
            guard let stream = callbacks.stream else { throw CancellationError() }
            leftOut = [:]
            return stream
        }
        try await stream.updateContentFilter(contentFilter)
        lock.withLock {
            if callbacks.stream === stream { leftOut = excluded }
        }
    }

    func leavesOut(_ app: ListedApp, session: Int) -> Bool {
        lock.withLock {
            (try? listings.check(session: session)) != nil
                && leftOut[app.processID] == app.bundleID
        }
    }

    func stop(session: Int) async {
        let running = lock.withLock { () -> SCStream? in
            guard listings.reset(to: session) else { return nil }
            leftOut = [:]
            defer { callbacks = AudioStreamCallbacks() }
            return callbacks.stream
        }
        try? await running?.stopCapture()
    }

    private func contentFilter(
        for filter: SystemAudioFilter,
        session: Int
    ) throws -> (SCContentFilter, [Int32: String]) {
        let latest = try lock.withLock {
            try listings.check(session: session)
            return listings.content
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
                lock.withLock {
                    guard callbacks.stream === stream else { return }
                    tally?.record(at: arrival, pts: pts, input: input, output: output)
                }
            }
        }
        guard let buffer = sampleBuffer.pcmBuffer() else { return }
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        input = duration
        guard
            let (resampler, onSamples) = lock.withLock({
                callbacks.output(for: stream, format: buffer.format)
            })
        else { return }
        guard let samples = resampler.convertedSamples(buffer) else { return }
        output = samples.count
        if !samples.isEmpty {
            onSamples(
                AudioSamples(
                    samples: samples,
                    startedAt: Date() - duration,
                    heardAt: .now - .seconds(duration)
                )
            )
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let onStop = lock.withLock { callbacks.stopped(stream) }
        onStop?("system audio stopped: \(error.localizedDescription)")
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
