import Foundation
import RecallCore

public struct AudioSamples: Sendable {
    private var parts: [Part] = []
    var startsAfterGap = false
    var leavesOutRecall = false
    public var samples: [Float]
    public var startedAt: Date
    public var heardAt: ContinuousClock.Instant
    var captured = CaptureTime.asHeard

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

extension AudioSamples {
    struct Part: Sendable {
        let range: Range<Int>
        let startedAt: Date
        let heardAt: ContinuousClock.Instant
        let heardUntil: ContinuousClock.Instant
        let leavesOutRecall: Bool
    }

    private func part(at offset: Int) -> Part {
        Part(
            range: offset..<(offset + samples.count),
            startedAt: startedAt,
            heardAt: heardAt,
            heardUntil: heardUntil,
            leavesOutRecall: leavesOutRecall
        )
    }

    mutating func append(_ piece: AudioSamples) {
        if parts.isEmpty { parts = [part(at: 0)] }
        parts.append(piece.part(at: samples.count))
        samples.append(contentsOf: piece.samples)
    }

    var partCount: Int { max(1, parts.count) }

    func part(_ index: Int) -> Part {
        parts.isEmpty ? part(at: 0) : parts[index]
    }
}

enum MeetingEndCheck {
    case complete, partial, unsafe
}

protocol AudioInput: AnyObject, Sendable {
    var bufferedGeneration: Int { get }
    func savePermission(generation: Int) -> AudioSavePermission
    func allowsBufferedAudio(generation: Int) -> Bool
    func beginBuffering(generation: Int)
    func endBuffering(generation: Int)
    func permission() -> AudioPermission
    func hasDevice() async -> Bool

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws

    func start(
        generation: Int,
        isAway: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws

    func stop() async

    func endingThrough(generation: Int) -> ContinuousClock.Instant?

    func stopAtMeetingEnd(generation: Int) async -> MeetingEndCheck

    func endingPermission(generation: Int) -> AudioSavePermission

    func closeMeetingEnd(generation: Int)

    func statusNote() -> String?

    func statusDetails() -> [String]

    func savingNothing() -> String?

    func discardHeld()

    var isStillClosing: Bool { get }

    func startedLate(generation: Int) -> Bool

    func missed(_ samples: ArraySlice<Float>)
}

extension AudioInput {
    var isStillClosing: Bool { false }

    var bufferedGeneration: Int { 0 }

    func hasDevice() async -> Bool { true }

    func beginBuffering(generation: Int) {}

    func endBuffering(generation: Int) {}

    func allowsBufferedAudio(generation: Int) -> Bool { true }

    func savePermission(generation: Int) -> AudioSavePermission {
        AudioSavePermission(automatic: false) { self.allowsBufferedAudio(generation: generation) }
    }

    func start(
        generation: Int,
        isAway: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        try await start(onSamples: onSamples, onStop: onStop)
    }

    func endingThrough(generation: Int) -> ContinuousClock.Instant? { nil }

    func stopAtMeetingEnd(generation: Int) async -> MeetingEndCheck {
        await stop()
        return .unsafe
    }

    func endingPermission(generation: Int) -> AudioSavePermission {
        AudioSavePermission(automatic: true) { false }
    }

    func closeMeetingEnd(generation: Int) {}

    func statusNote() -> String? { nil }

    func statusDetails() -> [String] { [] }

    func savingNothing() -> String? { nil }

    func discardHeld() {}

    func startedLate(generation: Int) -> Bool { false }

    func missed(_ samples: ArraySlice<Float>) {}
}

enum AudioInputError: Error, CustomStringConvertible {
    case noDevice(String)
    case notReady(String)
    case unsupportedFormat(String)

    var description: String {
        switch self {
        case .noDevice(let what): "no \(what) found"
        case .notReady(let what): "the \(what) isn’t ready"
        case .unsupportedFormat(let format): "cannot convert audio format \(format)"
        }
    }
}
