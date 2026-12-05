import Foundation
import RecallCore

public struct SubsystemStates: Codable, Equatable, Sendable {
    public var capture: String
    public var video: String
    public var audio: String
    public var indexer: String

    public init(capture: String, video: String, audio: String, indexer: String) {
        self.capture = capture
        self.video = video
        self.audio = audio
        self.indexer = indexer
    }

    public static func derive(
        running: Bool,
        asleep: Bool,
        away: [AwayReason],
        control: RecordingState,
        visualRecordAllowed: Bool
    ) -> SubsystemStates {
        let awayLine = "away (\(away.map(\.rawValue).joined(separator: ", ")))"
        var block: String?
        var indexer = "running"
        if asleep {
            block = "asleep"
            indexer = "asleep"
        } else if !running {
            block = "stopped"
            indexer = "stopped"
        } else if control.paused {
            block = "paused"
        } else if !away.isEmpty {
            block = awayLine
        }
        if !asleep, running, !away.isEmpty {
            indexer = awayLine
        }
        let pixelsOn = visualRecordAllowed && control.visualRecordEnabled
        return SubsystemStates(
            capture: block ?? "recording",
            video: block ?? (pixelsOn ? "recording" : "off"),
            audio: block ?? "mic on, system audio \(control.callMode ? "on" : "off")",
            indexer: indexer
        )
    }
}

public struct LifecycleStatus: Codable, Equatable, Sendable {
    public var lastTransition: SystemEvent?
    public var origin: TransitionOrigin?
    public var at: Date?
    public var outcome: String?
    public var asleep: Bool
    public var away: [String]
    public var subsystems: SubsystemStates
    public var handledRequestAt: Date?
    public var refusedRequest: String?
    public var note: String?
    public var power: String?

    public init(
        lastTransition: SystemEvent? = nil,
        origin: TransitionOrigin? = nil,
        at: Date? = nil,
        outcome: String? = nil,
        asleep: Bool = false,
        away: [String] = [],
        subsystems: SubsystemStates,
        handledRequestAt: Date? = nil,
        refusedRequest: String? = nil,
        note: String? = nil,
        power: String? = nil
    ) {
        self.lastTransition = lastTransition
        self.origin = origin
        self.at = at
        self.outcome = outcome
        self.asleep = asleep
        self.away = away
        self.subsystems = subsystems
        self.handledRequestAt = handledRequestAt
        self.refusedRequest = refusedRequest
        self.note = note
        self.power = power
    }
}
