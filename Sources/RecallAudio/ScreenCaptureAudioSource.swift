import AVFoundation
import CoreGraphics
import ScreenCaptureKit

final class ScreenCaptureAudioSource: NSObject, SystemAudioSource, @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "io.github.harsha0912.recall.system-audio")
    private var stream: SCStream?
    private var content: SCShareableContent?
    private var resampler: AudioResampler?
    private var onSamples: (@Sendable (AudioSamples) -> Void)?
    private var onStop: (@Sendable (String) -> Void)?

    func permission() -> AudioPermission {
        CGPreflightScreenCaptureAccess() ? .granted : .missing("Screen Recording")
    }

    func listedApps() async throws -> [ListedApp] {
        let content = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: false
        )
        lock.withLock { self.content = content }
        return content.applications.map {
            ListedApp(processID: $0.processID, bundleID: $0.bundleIdentifier)
        }
    }

    func start(
        filter: SystemAudioFilter,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        let contentFilter = try contentFilter(for: filter)
        let stream = SCStream(
            filter: contentFilter,
            configuration: Self.configuration,
            delegate: self
        )
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        lock.withLock {
            self.onSamples = onSamples
            self.onStop = onStop
            self.resampler = nil
            self.stream = stream
        }
        try await stream.startCapture()
    }

    func update(filter: SystemAudioFilter) async throws {
        let contentFilter = try contentFilter(for: filter)
        guard let stream = lock.withLock({ self.stream }) else { return }
        try await stream.updateContentFilter(contentFilter)
    }

    func stop() async {
        let running = lock.withLock {
            defer {
                stream = nil
                onSamples = nil
                onStop = nil
            }
            return stream
        }
        try? await running?.stopCapture()
    }

    private func contentFilter(for filter: SystemAudioFilter) throws -> SCContentFilter {
        guard let content = lock.withLock({ self.content }), let display = content.displays.first
        else {
            throw AudioInputError.noDevice("display")
        }
        switch filter {
        case .hearingNothing:
            return SCContentFilter(display: display, including: [], exceptingWindows: [])
        case .leavingOut(let excluded):
            return SCContentFilter(
                display: display,
                excludingApplications: content.applications.filter {
                    excluded.contains($0.processID)
                },
                exceptingWindows: []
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

extension ScreenCaptureAudioSource: SCStreamOutput, SCStreamDelegate {
    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .audio, let buffer = sampleBuffer.pcmBuffer() else { return }
        let (resampler, onSamples) = lock.withLock {
            if self.resampler?.inputFormat != buffer.format {
                self.resampler = try? AudioResampler(from: buffer.format)
            }
            return (self.resampler, self.onSamples)
        }
        guard let resampler, let onSamples else { return }
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        let samples = resampler.convert(buffer)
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
        let onStop = lock.withLock {
            defer { self.stream = nil }
            return self.onStop
        }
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
