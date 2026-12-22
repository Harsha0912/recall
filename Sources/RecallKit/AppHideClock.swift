import Foundation

package struct AppHideClock {
    package static let tolerance: TimeInterval = 1

    private var wall: Date
    private var steady: ContinuousClock.Instant

    package init(now: Date = Date(), steady: ContinuousClock.Instant = .now) {
        wall = now
        self.steady = steady
    }

    package mutating func check(
        dataDirectory: URL,
        now: Date = Date(),
        steady instant: ContinuousClock.Instant = .now
    ) throws {
        let elapsed = (instant - steady) / .seconds(1)
        let expected = wall.addingTimeInterval(elapsed)
        if now < expected.addingTimeInterval(-Self.tolerance) {
            try ConfigFile.extendAppHides(
                from: expected,
                to: now,
                unseen: elapsed + Self.tolerance,
                dataDirectory: dataDirectory
            )
        }
        wall = now
        steady = instant
    }
}
