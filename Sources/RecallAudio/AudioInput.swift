import Foundation
import RecallCore

/// A piece of audio from an input, already at 16 kHz mono.
public struct AudioSamples: Sendable {
    public var samples: [Float]
    /// Wall-clock time of the first sample.
    public var startedAt: Date

    public init(samples: [Float], startedAt: Date) {
        self.samples = samples
        self.startedAt = startedAt
    }
}

/// Whether an input may record, checked without ever showing a dialog.
public enum AudioPermission: Equatable, Sendable {
    case granted
    /// Not granted. The value is the permission's name in System Settings.
    case missing(String)
}

/// One source of sound: the microphone or system audio.
///
/// `StreamRecorder` drives it. The real inputs are `MicrophoneInput` and
/// `SystemAudioInput`. Tests use a fake that hands over generated samples,
/// so CI never needs a microphone or a permission.
protocol AudioInput: AnyObject, Sendable {
    /// Checked before every start. Must never show a permission dialog.
    func permission() -> AudioPermission

    /// Starts delivering audio to `onSamples`, from the input's own thread.
    /// `onStop` is called if the input stops by itself, for example when the
    /// audio device changes or the Mac's audio system restarts.
    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws

    /// Stops delivering audio. Safe to call when already stopped.
    func stop() async

    /// A short note for the status line while recording, such as why the
    /// input hears nothing right now. Nil when there is nothing to say.
    func statusNote() -> String?

    func discardHeld()
}

extension AudioInput {
    func statusNote() -> String? { nil }

    func discardHeld() {}
}

/// Why an input could not start.
enum AudioInputError: Error, CustomStringConvertible {
    case noDevice(String)
    case unsupportedFormat(String)

    var description: String {
        switch self {
        case .noDevice(let what): "no \(what) found"
        case .unsupportedFormat(let format): "cannot convert audio format \(format)"
        }
    }
}
