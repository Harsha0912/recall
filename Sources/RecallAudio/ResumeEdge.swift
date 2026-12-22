struct ResumeEdge {
    static let unknownTimeWait: Duration = .seconds(2)

    private let openedAt: SuspendingClock.Instant?
    private var wasAway = false
    private var heardFrom: ContinuousClock.Instant?
    private var capturedFrom: SuspendingClock.Instant?

    init(openedAt: SuspendingClock.Instant? = nil) {
        self.openedAt = openedAt
    }

    mutating func away() {
        wasAway = true
        heardFrom = nil
        capturedFrom = nil
    }

    mutating func allows(
        _ piece: AudioSamples,
        at now: ContinuousClock.Instant,
        uptime: SuspendingClock.Instant
    ) -> Bool {
        if wasAway {
            wasAway = false
            heardFrom = now
            capturedFrom = uptime
        }
        if case .asHeard = piece.captured, let heardFrom, piece.heardAt < heardFrom { return false }
        guard let from = capturedFrom ?? openedAt else { return true }
        return switch piece.captured {
        case .asHeard: true
        case .at(let began): began >= from
        case .unknown: uptime - from >= Self.unknownTimeWait
        }
    }
}

enum CaptureTime: Equatable, Sendable {
    static let oldestUsable = 60.0

    case asHeard
    case at(SuspendingClock.Instant)
    case unknown

    init(secondsAgo: Double?, uptime: SuspendingClock.Instant = .now) {
        guard let secondsAgo, secondsAgo > 0, secondsAgo < Self.oldestUsable else {
            self = .unknown
            return
        }
        self = .at(uptime - .seconds(secondsAgo))
    }
}
