import AVFoundation
import CoreAudio
import os

final class MicrophoneInput: AudioInput, @unchecked Sendable {
    static let ioBufferFrames: UInt32 = 4096
    private let lock = NSRecursiveLock()
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private var starts = 0
    private let listenerQueue = DispatchQueue(label: "io.github.harsha0912.recall.audio-input")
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
            starts += 1
            let device = MicrophoneDevice.watchedBuiltIn(
                watch: { watchDefaultInput(onStop: onStop) },
                unwatch: removeDefaultInputListener
            )
            defer {
                if self.engine == nil { removeDefaultInputListener() }
            }
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let usesBuiltIn = device.map { Self.select($0, on: input) } ?? false
            if !usesBuiltIn { removeDefaultInputListener() }
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw AudioInputError.noDevice("microphone")
            }
            let deviceRate = input.inputFormat(forBus: 0).sampleRate
            guard !usesBuiltIn || format.sampleRate == deviceRate else {
                throw AudioInputError.unsupportedFormat(
                    "\(format.sampleRate) Hz from a \(deviceRate) Hz microphone"
                )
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

    private static func select(_ id: AudioDeviceID, on input: AVAudioInputNode) -> Bool {
        guard let unit = input.audioUnit else { return false }
        var device = id
        let status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &device,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if status != noErr {
            AudioLog.logger.error("built-in mic not selected: \(status, privacy: .public)")
            return false
        }
        AudioLog.logger.info("mic uses the built-in microphone, the default input is Bluetooth")
        return true
    }

    private func watchDefaultInput(onStop: @escaping @Sendable (String) -> Void) -> Bool {
        let start = starts
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let stopped = self.lock.withLock {
                guard self.starts == start, self.defaultInputListener != nil else { return false }
                self.stopLocked()
                return true
            }
            if stopped {
                onStop("the audio device changed")
            }
        }
        var defaultInput = MicrophoneDevice.address(kAudioHardwarePropertyDefaultInputDevice)
        let status = AudioObjectAddPropertyListenerBlock(
            MicrophoneDevice.system,
            &defaultInput,
            listenerQueue,
            block
        )
        guard status == noErr else {
            AudioLog.logger.error("cannot watch default input: \(status, privacy: .public)")
            return false
        }
        defaultInputListener = block
        return true
    }

    private func removeDefaultInputListener() {
        if let defaultInputListener {
            var defaultInput = MicrophoneDevice.address(kAudioHardwarePropertyDefaultInputDevice)
            AudioObjectRemovePropertyListenerBlock(
                MicrophoneDevice.system,
                &defaultInput,
                listenerQueue,
                defaultInputListener
            )
            self.defaultInputListener = nil
        }
    }

    private func stopLocked() {
        removeObserver()
        removeDefaultInputListener()
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }
        batcher?.close()
        batcher = nil
    }

    private func removeObserver() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        observer = nil
    }
}
