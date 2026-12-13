import Foundation
import RecallCore

public struct AudioSamples: Sendable {
    public var samples: [Float]
    public var startedAt: Date
    public var heardAt: ContinuousClock.Instant

    public init(samples: [Float], startedAt: Date, heardAt: ContinuousClock.Instant) {
        self.samples = samples
        self.startedAt = startedAt
        self.heardAt = heardAt
    }
}

public enum AudioPermission: Equatable, Sendable {
    case granted
    case missing(String)
}

protocol AudioInput: AnyObject, Sendable {
    func permission() -> AudioPermission

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws

    func stop() async

    func statusNote() -> String?

    func statusDetails() -> [String]

    func savingNothing() -> String?

    func discardHeld()
}

extension AudioInput {
    func statusNote() -> String? { nil }

    func statusDetails() -> [String] { [] }

    func savingNothing() -> String? { nil }

    func discardHeld() {}
}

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
