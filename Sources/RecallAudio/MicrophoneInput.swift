import AVFoundation
import CoreAudio
import os

final class MicrophoneInput: AudioInput, @unchecked Sendable {
    let lock = NSRecursiveLock()
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private var starts = 0
    private let listenerQueue = DispatchQueue(label: "io.github.harsha0912.recall.audio-input")
    private let batcher = OSAllocatedUnfairLock<AudioSampleBatcher?>(initialState: nil)

    private let isAway: @Sendable () -> Bool
    private let isPaused: @Sendable () -> Bool

    init(
        isAway: @escaping @Sendable () -> Bool,
        isPaused: @escaping @Sendable () -> Bool = { false }
    ) {
        self.isAway = isAway
        self.isPaused = isPaused
    }

    func savePermission(generation: Int) -> AudioSavePermission {
        AudioSavePermission(automatic: false) { [isPaused] in !isPaused() }
    }

    func permission() -> AudioPermission {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            ? .granted : .missing("Microphone")
    }

    func hasDevice() async -> Bool { MicrophoneDevice.isAnyConnected() }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        try lock.withLock {
            stopLocked()
            starts += 1
            let start = starts
            let changed: @Sendable () -> Void = { [weak self] in
                DispatchQueue.global().async { [weak self] in
                    guard let self else { return }
                    let stopped = self.lock.withLock {
                        guard self.starts == start, self.engine != nil else { return false }
                        self.stopLocked()
                        return true
                    }
                    if stopped { onStop("the audio device changed") }
                }
            }
            let startup = MicrophoneDevice.startup(watch: { watchDefaultInput(changed) })
            defer {
                if self.engine == nil { removeDefaultInputListener() }
            }
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let usesBuiltIn = startup?.builtIn.map { Self.select($0, on: input) } ?? false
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
            let resampler = try AudioResampler(from: format)
            let batcher = AudioSampleBatcher(isAway: isAway, deliver: onSamples)
            let firstBuffer = OSAllocatedUnfairLock(initialState: true)
            input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, time in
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
                var piece = AudioSamples(
                    samples: samples,
                    startedAt: Date() - duration,
                    heardAt: .now - .seconds(duration)
                )
                let uptime = SuspendingClock.now
                piece.captured = CaptureTime(
                    secondsAgo: time.isHostTimeValid
                        ? AVAudioTime.seconds(forHostTime: mach_absolute_time())
                            - AVAudioTime.seconds(forHostTime: time.hostTime) : nil,
                    uptime: uptime
                )
                batcher.add(piece)
            }
            self.batcher.withLock { $0 = batcher }
            observer = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: engine,
                queue: nil
            ) { _ in changed() }
            engine.prepare()
            do {
                try engine.start()
            } catch {
                input.removeTap(onBus: 0)
                removeObserver()
                self.batcher.withLock { $0 = nil }
                throw error
            }
            batcher.started()
            self.engine = engine
            startup?.handOffToEngine(
                pinned: usesBuiltIn,
                unwatch: removeDefaultInputListener,
                changed: changed
            )
        }
    }

    func stop() async {
        lock.withLock { stopLocked() }
    }

    func savingNothing() -> String? {
        batcher.withLock { $0 }?.deliveryIssue()
    }

    func discardHeld() {
        batcher.withLock { $0 }?.discard()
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

    private func watchDefaultInput(_ changed: @escaping @Sendable () -> Void) -> Bool {
        let block: AudioObjectPropertyListenerBlock = { _, _ in changed() }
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
        let closing = batcher.withLock { current in
            defer { current = nil }
            return current
        }
        closing?.close()
    }

    private func removeObserver() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        observer = nil
    }
}
