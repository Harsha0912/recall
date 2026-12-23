import AVFoundation
import CoreAudio
import RecallAudioEngine
import os

struct MicrophoneMisfits: Sendable {
    enum Step {
        case report, restart
    }

    static let limit = 10

    private var inARow = 0
    private var reported = false

    mutating func next(fits: Bool) -> Step? {
        guard !fits else {
            inARow = 0
            return nil
        }
        inARow += 1
        if inARow == Self.limit { return .restart }
        guard !reported else { return nil }
        reported = true
        return .report
    }
}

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
    private let isAnyConnected: @Sendable () -> Bool

    init(
        isAway: @escaping @Sendable () -> Bool,
        isPaused: @escaping @Sendable () -> Bool = { false },
        isAnyConnected: @escaping @Sendable () -> Bool = { MicrophoneDevice.isAnyConnected() }
    ) {
        self.isAway = isAway
        self.isPaused = isPaused
        self.isAnyConnected = isAnyConnected
    }

    func savePermission(generation: Int) -> AudioSavePermission {
        AudioSavePermission(automatic: false) { [isPaused] in !isPaused() }
    }

    func permission() -> AudioPermission {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            ? .granted : .missing("Microphone")
    }

    func hasDevice() async -> Bool { isAnyConnected() }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        try lock.withLock {
            stopLocked()
            starts += 1
            let start = starts
            guard isAnyConnected() else { throw AudioInputError.noDevice("microphone") }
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
            let input = try SafeAudioEngine.input(of: engine)
            let usesBuiltIn = startup?.builtIn.map { Self.select($0, on: input) } ?? false
            let format = try SafeAudioEngine.outputFormat(of: input)
            let deviceFormat = try SafeAudioEngine.inputFormat(of: input)
            guard MicrophoneDevice.hasSound(rate: format.sampleRate, channels: format.channelCount),
                MicrophoneDevice.hasSound(
                    rate: deviceFormat.sampleRate,
                    channels: deviceFormat.channelCount
                )
            else {
                throw AudioInputError.notReady("microphone")
            }
            let deviceRate = deviceFormat.sampleRate
            guard !usesBuiltIn || format.sampleRate == deviceRate else {
                throw AudioInputError.unsupportedFormat(
                    "\(format.sampleRate) Hz from a \(deviceRate) Hz microphone"
                )
            }
            let gain = MicrophoneDevice.gain(
                transport: startup?.opened(pinned: usesBuiltIn)
                    .flatMap(MicrophoneDevice.transport),
                channels: format.channelCount
            )
            let resampler = try AudioResampler(from: format, gain: gain)
            let batcher = AudioSampleBatcher(isAway: isAway, deliver: onSamples)
            let firstBuffer = OSAllocatedUnfairLock(initialState: true)
            let misfits = OSAllocatedUnfairLock(initialState: MicrophoneMisfits())
            try SafeAudioEngine.installTap(on: input, bufferSize: 4096, format: format) {
                buffer,
                time in
                let duration = Double(buffer.frameLength) / format.sampleRate
                let isFirst = firstBuffer.withLock { first in
                    defer { first = false }
                    return first
                }
                if isFirst {
                    let frames = buffer.frameLength
                    let rate = format.sampleRate
                    let channels = format.channelCount
                    let gain = resampler.gain
                    AudioLog.logger.info(
                        "mic tap \(frames, privacy: .public) frames, \(rate, privacy: .public) Hz, \(channels, privacy: .public) channels, gain \(gain, privacy: .public)"
                    )
                }
                let fits = resampler.fits(buffer)
                let step = misfits.withLock { $0.next(fits: fits) }
                if step == .report {
                    let rate = buffer.format.sampleRate
                    let channels = buffer.format.channelCount
                    AudioLog.logger.error(
                        "mic buffer doesn't fit: \(rate, privacy: .public) Hz, \(channels, privacy: .public) channels"
                    )
                } else if step == .restart {
                    AudioLog.logger.error("mic buffers still don't fit, restarting")
                    changed()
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
            do {
                try SafeAudioEngine.start(engine)
            } catch {
                SafeAudioEngine.stop(engine)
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
        guard let unit = SafeAudioEngine.audioUnit(of: input) else { return false }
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
            SafeAudioEngine.stop(engine)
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
