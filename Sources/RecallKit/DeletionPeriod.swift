import Foundation

public struct ClockSetBack: Error, Equatable, CustomStringConvertible {
    public var description: String {
        "the clock was set back, so new recordings may carry times from the chosen period"
    }

    package init() {}
}

public struct DeletionPeriod: Equatable, Sendable {
    static let clockTolerance: TimeInterval = 0.5

    public let start: Date
    public let end: Date
    private let chosen: ContinuousClock.Instant

    public init(minutes: Int, now: Date = Date(), instant: ContinuousClock.Instant = .now) {
        start = now.addingTimeInterval(-Double(minutes) * 60)
        end = now
        chosen = instant
    }

    func clockWasSetBack(now: Date, instant: ContinuousClock.Instant) -> Bool {
        let passed = (instant - chosen) / .seconds(1)
        return now.timeIntervalSince(end) < passed - Self.clockTolerance
    }

    package static func text(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .standard)
    }

    package var retryNote: String {
        "Try Again deletes the time you chose first, from \(Self.text(start)) to "
            + "\(Self.text(end)). What Recall recorded later stays, and so does anything with a "
            + "wrong, later date. Only recordings of Recall’s own windows go up to now, with "
            + "everything else in those videos, because they may show what you’re deleting."
            + "\n\nIf you close this or quit Recall, it forgets that time. Delete Recent in the "
            + "menu counts back from the moment you choose it, so choose a longer time there."
    }

    package var clockNote: String {
        "This Mac’s clock was set back, so Recall can’t tell new recordings from the ones you "
            + "chose, and this try deleted nothing. \(laterNote)"
    }

    package var missedNote: String {
        "Recall couldn’t reach your history, so this try deleted nothing. \(laterNote)"
    }

    package var unfinishedNote: String {
        "This try did not finish, so some recordings may remain. \(laterNote)"
    }

    private var laterNote: String {
        "You chose \(Self.text(start)) to \(Self.text(end)). To delete that time, choose a period "
            + "in Delete Recent that reaches back far enough. It also deletes everything newer."
    }
}
