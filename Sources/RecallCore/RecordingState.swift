import Foundation

public struct RecordingState: Equatable, Codable, Sendable {
    public var paused: Bool {
        didSet {
            pausedUntil = nil
            driveSignInHold = nil
        }
    }
    private var driveSignInHold: Bool?
    public var pausedUntil: Date?
    public var callMode: Bool
    public var visualRecordEnabled: Bool
    public var discardBuffersRequestedAt: Date?
    public var simulation: SimulationRequest?
    public var request: AppRequest?
    public var isAway = false
    public var screenAway = false

    public init(
        paused: Bool = false,
        callMode: Bool = false,
        visualRecordEnabled: Bool = true,
        discardBuffersRequestedAt: Date? = nil,
        pausedUntil: Date? = nil
    ) {
        self.paused = paused
        self.pausedUntil = pausedUntil
        self.callMode = callMode
        self.visualRecordEnabled = visualRecordEnabled
        self.discardBuffersRequestedAt = discardBuffersRequestedAt
    }

    public init(from decoder: Decoder) throws {
        let defaults = RecordingState()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        paused = try container.decodeIfPresent(Bool.self, forKey: .paused) ?? defaults.paused
        callMode = try container.decodeIfPresent(Bool.self, forKey: .callMode) ?? defaults.callMode
        visualRecordEnabled =
            try container.decodeIfPresent(Bool.self, forKey: .visualRecordEnabled)
            ?? defaults.visualRecordEnabled
        discardBuffersRequestedAt = try container.decodeIfPresent(
            Date.self,
            forKey: .discardBuffersRequestedAt
        )
        driveSignInHold = try container.decodeIfPresent(Bool.self, forKey: .driveSignInHold)
        pausedUntil = try container.decodeIfPresent(Date.self, forKey: .pausedUntil)
        simulation = try container.decodeIfPresent(SimulationRequest.self, forKey: .simulation)
        request = try container.decodeIfPresent(AppRequest.self, forKey: .request)
    }

    public static let unreadable = RecordingState(paused: true)

    public func timedPauseIsOver(at now: Date) -> Bool {
        guard paused, let pausedUntil else { return false }
        return now >= pausedUntil
    }

    package mutating func holdForDriveSignIn() {
        guard !paused else { return }
        paused = true
        driveSignInHold = true
    }

    package var discardsBufferedMedia: Bool { paused && driveSignInHold != true }

    public var isStopped: Bool { paused || isAway }

    public var recordsSystemAudio: Bool { !isStopped && callMode }

    public var recordsScreen: Bool { !isStopped && !screenAway }

    public var recordsScreenPixels: Bool { recordsScreen && visualRecordEnabled }

    private enum CodingKeys: String, CodingKey {
        case paused, callMode, visualRecordEnabled, discardBuffersRequestedAt, pausedUntil
        case simulation, request, driveSignInHold
    }
}
