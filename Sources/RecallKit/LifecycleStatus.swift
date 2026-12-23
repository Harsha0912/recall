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
        wanted: Bool,
        running: Bool?,
        asleep: Bool,
        away: [AwayReason],
        control: RecordingState,
        visualRecordAllowed: Bool,
        trouble: SourceTrouble = [],
        pausing: Bool = false
    ) -> SubsystemStates {
        let awayLine = "away (\(away.map(\.rawValue).joined(separator: ", ")))"
        let paused = pausing ? "pausing" : "paused"
        if asleep {
            return SubsystemStates(
                capture: "asleep",
                video: "asleep",
                audio: "asleep",
                indexer: "asleep"
            )
        }
        guard let running, running == wanted else {
            let starting = control.paused ? paused : "starting"
            let moving = wanted ? starting : "stopping"
            return SubsystemStates(capture: moving, video: moving, audio: moving, indexer: moving)
        }
        if !running {
            return SubsystemStates(
                capture: "stopped",
                video: "stopped",
                audio: "stopped",
                indexer: "stopped"
            )
        }
        let sessionAway = away.contains { $0.stopsAudio }
        let screenBlock: String? = control.paused ? paused : (away.isEmpty ? nil : awayLine)
        let audioBlock: String? = control.paused ? paused : (sessionAway ? awayLine : nil)
        let pixelsOn = visualRecordAllowed && control.visualRecordEnabled
        let missing = "not recording"
        let video = trouble.contains(.video) ? missing : "recording"
        let microphone =
            control.microphoneEnabled ? (trouble.contains(.microphone) ? missing : "on") : "off"
        let system = trouble.contains(.systemAudio) ? missing : "on"
        return SubsystemStates(
            capture: screenBlock ?? (trouble.contains(.screenText) ? missing : "recording"),
            video: screenBlock ?? (pixelsOn ? video : "off"),
            audio: audioBlock
                ?? "mic \(microphone), system audio \(control.callMode ? system : "off")",
            indexer: sessionAway ? awayLine : "running"
        )
    }
}

public struct LifecycleStatus: Codable, Equatable, Sendable {
    public var lastTransition: String?
    public var origin: String?
    public var at: Date?
    public var outcome: String?
    public var asleep: Bool
    public var away: [String]
    public var subsystems: SubsystemStates
    public var handledRequestAt: Date?
    public var refusedRequest: String?
    public var note: String?
    public var power: String?
    public var stillStopping: [String]?
    public var lockCheck: String?

    public init(
        lastTransition: String? = nil,
        origin: String? = nil,
        at: Date? = nil,
        outcome: String? = nil,
        asleep: Bool = false,
        away: [String] = [],
        subsystems: SubsystemStates,
        handledRequestAt: Date? = nil,
        refusedRequest: String? = nil,
        note: String? = nil,
        power: String? = nil,
        stillStopping: [String]? = nil,
        lockCheck: String? = nil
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
        self.stillStopping = stillStopping
        self.lockCheck = lockCheck
    }

    public var subsystemLine: String {
        "capture \(subsystems.capture); video \(subsystems.video); "
            + "audio \(subsystems.audio); indexer \(subsystems.indexer)"
    }

    public var transitionLine: String? {
        guard let lastTransition else { return nil }
        let source = origin.map { " (\($0))" } ?? ""
        let result = outcome.map { ": \($0)" } ?? ""
        return "\(lastTransition)\(source)\(result)"
    }
}
