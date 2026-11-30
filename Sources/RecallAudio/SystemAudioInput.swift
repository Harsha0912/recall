import AVFoundation
import AppKit
import CoreGraphics
import ScreenCaptureKit

/// What the Mac plays (the other side of a call), through ScreenCaptureKit.
///
/// An `SCStream` with `capturesAudio` gets the mix of every app's sound,
/// minus the apps its filter excludes: the apps `silencedApps` names (the
/// exclusion list, and browsers with a window we must not record). While
/// a silenced app runs that ScreenCaptureKit does not list (it has no
/// window), the filter leaves out every app, so nothing is heard. The
/// filter is checked again every two seconds and when an app launches.
/// It keeps `excludesCurrentProcessAudio` off: Recall plays no sound, and
/// with it on, macOS also silenced apps started from the same terminal as
/// `recall audio record`, so the clip was all zeros. The stream has to
/// name a display even for audio only, so it asks for a 2 by 2 pixel picture
/// once a second and ignores it. It needs the Screen Recording permission,
/// which the visual record needs too. DECISIONS.md says why we picked this
/// over Core Audio process taps.
final class SystemAudioInput: NSObject, AudioInput, @unchecked Sendable {
    let lock = NSLock()
    private let queue = DispatchQueue(label: "io.github.harsha0912.recall.system-audio")
    var stream: SCStream?
    private var resampler: AudioResampler?
    private var onSamples: (@Sendable (AudioSamples) -> Void)?
    private var onStop: (@Sendable (String) -> Void)?
    var excludedProcessIDs: Set<Int32>?
    var refreshTask: Task<Void, Never>?
    var launchObserver: NSObjectProtocol?
    /// Why the filter hears nothing right now, or nil.
    var note: String?
    let silencedApps: SilencedApps

    init(silencedApps: @escaping SilencedApps) {
        self.silencedApps = silencedApps
    }

    func statusNote() -> String? {
        lock.withLock { note }
    }

    func permission() -> AudioPermission {
        // Preflight only reads the setting. Touching ScreenCaptureKit without
        // the permission would show a dialog, so start() never runs without it.
        CGPreflightScreenCaptureAccess() ? .granted : .missing("Screen Recording")
    }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        await stop()
        // Every app, not only those with a window on screen, so an excluded
        // app playing sound from a hidden window is still left out.
        let content = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: false
        )
        guard let display = content.displays.first else {
            throw AudioInputError.noDevice("display")
        }
        let excluded = await processIDsToExclude(content)
        let filter = Self.filter(display: display, content: content, excluding: excluded)
        let stream = SCStream(filter: filter, configuration: Self.configuration, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        // Without a screen output, ScreenCaptureKit logs a warning per frame.
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        lock.withLock {
            self.onSamples = onSamples
            self.onStop = onStop
            self.resampler = nil
            self.stream = stream
            self.excludedProcessIDs = excluded
        }
        try await stream.startCapture()
        Self.log(excluded)
        startRefreshing()
    }

    func stop() async {
        let (running, refresh, observer) = lock.withLock {
            defer {
                stream = nil
                onSamples = nil
                onStop = nil
                refreshTask = nil
                launchObserver = nil
                excludedProcessIDs = nil
            }
            return (stream, refreshTask, launchObserver)
        }
        refresh?.cancel()
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        try? await running?.stopCapture()
    }

    /// Audio only: mono at 16 kHz, so the resampler has little to do.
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

extension SystemAudioInput: SCStreamOutput, SCStreamDelegate {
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
            onSamples(AudioSamples(samples: samples, startedAt: Date() - duration))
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
    /// Copies this sample buffer's audio into an `AVAudioPCMBuffer`.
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
