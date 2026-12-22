import Foundation

public struct RecordingState: Equatable, Codable, Sendable {
    public var paused: Bool {
        didSet { pausedUntil = nil }
    }
    public var pausedUntil: Date?
    public var callMode: Bool
    public var visualRecordEnabled: Bool
    public var discardBuffersRequestedAt: Date?
    public var simulation: SimulationRequest?
    public var request: AppRequest?
    public var updateStop: UpdateStopRequest?
    public var isAway = false
    public var screenAway = false
    private var trial: VisualTrial?
    private var ownWindowChoice: OwnWindowRecording?
    private var ownWindowMore: Bool?

    public var ownWindows: OwnWindowRecording {
        get { ownWindowChoice ?? .off }
        set { ownWindowChoice = newValue == .off ? nil : newValue }
    }

    public var ownWindowsMore: Bool {
        get { ownWindowMore ?? false }
        set { ownWindowMore = newValue ? true : nil }
    }

    public var visualTrial: VisualTrial {
        get { trial ?? .off }
        set { trial = newValue == .off ? nil : newValue }
    }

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
        pausedUntil = try container.decodeIfPresent(Date.self, forKey: .pausedUntil)
        simulation = try container.decodeIfPresent(SimulationRequest.self, forKey: .simulation)
        request = try container.decodeIfPresent(AppRequest.self, forKey: .request)
        updateStop = try? container.decodeIfPresent(UpdateStopRequest.self, forKey: .updateStop)
        visualTrial = (try? container.decodeIfPresent(VisualTrial.self, forKey: .trial)) ?? .off
        ownWindows =
            (try? container.decodeIfPresent(OwnWindowRecording.self, forKey: .ownWindowChoice))
            ?? .off
        ownWindowsMore =
            (try? container.decodeIfPresent(Bool.self, forKey: .ownWindowMore)) ?? false
    }

    public static let unreadable = RecordingState(paused: true)

    public func timedPauseIsOver(at now: Date) -> Bool {
        guard paused, let pausedUntil else { return false }
        return now >= pausedUntil
    }

    package mutating func pause(until end: Date) {
        paused = true
        pausedUntil = end
    }

    package func recordsMore(than old: RecordingState) -> Bool {
        let end = pausedUntil ?? .distantFuture
        let oldEnd = old.pausedUntil ?? .distantFuture
        if old.paused, !paused || end < oldEnd { return true }
        if callMode, !old.callMode { return true }
        if visualRecordEnabled, !old.visualRecordEnabled { return true }
        for marking in [false, true]
        where ownWindows.records(marking: marking) && !old.ownWindows.records(marking: marking) {
            return true
        }
        if ownWindowsMore, !old.ownWindowsMore { return true }
        let trial = visualTrial
        let oldTrial = old.visualTrial
        if trial.steadySampling, !oldTrial.steadySampling { return true }
        if trial.checkedBrowserWindows, !oldTrial.checkedBrowserWindows { return true }
        return trial.keepUnreadAddressLocally && !oldTrial.keepUnreadAddressLocally
    }

    public var isStopped: Bool { paused || isAway }

    public var recordsSystemAudio: Bool { !isStopped && callMode }

    public var recordsScreen: Bool { !isStopped && !screenAway }

    public var recordsScreenPixels: Bool { recordsScreen && visualRecordEnabled }

    private enum CodingKeys: String, CodingKey {
        case paused, callMode, visualRecordEnabled, discardBuffersRequestedAt, pausedUntil
        case simulation, request, updateStop
        case trial = "visualTrial"
        case ownWindowChoice = "ownWindows"
        case ownWindowMore = "ownWindowsMore"
    }
}
