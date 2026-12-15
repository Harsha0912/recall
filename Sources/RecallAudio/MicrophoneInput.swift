import AVFoundation
import CoreAudio
import os

final class MicrophoneInput: AudioInput, @unchecked Sendable {
    static let ioBufferFrames: UInt32 = 4096
    private let lock = NSRecursiveLock()
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var batcher: AudioSampleBatcher?

    private let isAway: @Sendable () -> Bool

    init(isAway: @escaping @Sendable () -> Bool) {
        self.isAway = isAway
    }

    func permission() -> AudioPermission {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            ? .granted : .missing("Microphone")
    }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        try lock.withLock {
            stopLocked()
            let engine = AVAudioEngine()
            let input = engine.inputNode
            if let unit = input.audioUnit {
                Self.chooseDevice(for: unit)
            }
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw AudioInputError.noDevice("microphone")
            }
            if let unit = input.audioUnit {
                var frames = Self.ioBufferFrames
                let status = AudioUnitSetProperty(
                    unit,
                    kAudioDevicePropertyBufferFrameSize,
                    kAudioUnitScope_Global,
                    0,
                    &frames,
                    UInt32(MemoryLayout<UInt32>.size)
                )
                if status != noErr {
                    AudioLog.logger.error("mic IO buffer size not set: \(status, privacy: .public)")
                }
            }
            let resampler = try AudioResampler(from: format)
            let batcher = AudioSampleBatcher(isAway: isAway, deliver: onSamples)
            let firstBuffer = OSAllocatedUnfairLock(initialState: true)
            input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
                let duration = Double(buffer.frameLength) / format.sampleRate
                let isFirst = firstBuffer.withLock { first in
                    defer { first = false }
                    return first
                }
                if isFirst {
                    let frames = buffer.frameLength
                    let rate = format.sampleRate
                    AudioLog.logger.info(
                        "mic tap \(frames, privacy: .public) frames, \(rate, privacy: .public) Hz"
                    )
                }
                let samples = resampler.convert(buffer)
                batcher.add(
                    AudioSamples(
                        samples: samples,
                        startedAt: Date() - duration,
                        heardAt: .now - .seconds(duration)
                    )
                )
            }
            self.batcher = batcher
            observer = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: engine,
                queue: nil
            ) { [weak self] _ in
                self?.lock.withLock { self?.stopLocked() }
                onStop("the audio device changed")
            }
            engine.prepare()
            do {
                try engine.start()
            } catch {
                input.removeTap(onBus: 0)
                removeObserver()
                self.batcher = nil
                throw error
            }
            self.engine = engine
        }
    }

    func stop() async {
        lock.withLock { stopLocked() }
    }

    func discardHeld() {
        lock.withLock { batcher?.discard() }
    }

    private func stopLocked() {
        removeObserver()
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }
        batcher?.close()
        batcher = nil
    }

    private static func chooseDevice(for unit: AudioUnit) {
        guard let defaultID = MicrophoneDevice.defaultInputID() else { return }
        let devices = MicrophoneDevice.all()
        let chosenID = MicrophoneDevice.preferred(among: devices, defaultID: defaultID)
        let chosen = devices.first(where: { $0.id == chosenID })
        let transport = chosen?.transportName ?? "unknown"
        AudioLog.logger.info("mic device \(transport, privacy: .public)")
        guard chosenID != defaultID else { return }
        var deviceID = chosenID
        let status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if status != noErr {
            AudioLog.logger.error("mic device not set: \(status, privacy: .public)")
        }
    }

    private func removeObserver() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        observer = nil
    }
}
