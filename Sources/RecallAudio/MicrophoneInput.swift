import AVFoundation

/// The microphone, through `AVAudioEngine`.
///
/// A tap on the engine's input node gets a buffer about every 85 ms in the
/// device's own format, and `AudioResampler` turns it into 16 kHz mono.
/// When the input device changes (headphones plugged in, AirPods connect),
/// macOS stops the engine and posts `AVAudioEngineConfigurationChange`. We
/// then report `onStop`, and `StreamRecorder` starts a fresh engine on the
/// new device a moment later.
///
/// The engine is not thread-safe, so every change happens under `lock`. It
/// is recursive because macOS can post the change notice from inside `start`.
final class MicrophoneInput: AudioInput, @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?

    func permission() -> AudioPermission {
        // Only reads the setting. Asking is left to "Request permissions…"
        // in the menu, so recording can never pop up a dialog.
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
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw AudioInputError.noDevice("microphone")
            }
            let resampler = try AudioResampler(from: format)
            input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
                let duration = Double(buffer.frameLength) / format.sampleRate
                let samples = resampler.convert(buffer)
                if !samples.isEmpty {
                    onSamples(AudioSamples(samples: samples, startedAt: Date() - duration))
                }
            }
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
                // For example when another app holds the microphone.
                input.removeTap(onBus: 0)
                removeObserver()
                throw error
            }
            self.engine = engine
        }
    }

    func stop() async {
        lock.withLock { stopLocked() }
    }

    private func stopLocked() {
        removeObserver()
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
    }

    private func removeObserver() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        observer = nil
    }
}
