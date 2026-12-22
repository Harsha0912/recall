import Foundation

package struct LatestRecord: Sendable {
    package let end: Date
    package let time: Date?
    package let checked: Date

    package init(before end: Date, time: Date?, checked: Date = .distantPast) {
        self.end = end
        self.time = time
        self.checked = checked
    }

    func kept(until end: Date, now: Date) -> Date? {
        guard self.end >= end, now >= checked else { return nil }
        return min(time?.addingTimeInterval(0.001) ?? .distantPast, end)
    }
}

package struct AppHideClock: Sendable {
    package static let tolerance: TimeInterval = 1
    private static let jitter: TimeInterval = 0.01

    private var wall: Date
    private var steady: ContinuousClock.Instant
    private var since: Date
    private var earlier: [ClosedRange<Date>] = []

    package init(now: Date = Date(), steady: ContinuousClock.Instant = .now) {
        wall = now
        since = now
        self.steady = steady
    }

    package static func resuming(
        in dataDirectory: URL,
        now: Date = Date(),
        steady: ContinuousClock.Instant = .now
    ) -> AppHideClock {
        guard let written = try? AppStatusFile.read(in: dataDirectory)?.writtenAt else {
            return AppHideClock(now: now, steady: steady)
        }
        let hides = (try? ConfigFile.load(dataDirectory: dataDirectory))?.claudeHidden.intervals
        let nearby = written.addingTimeInterval(2 * tolerance)
        let started = (hides ?? []).map(\.start).filter { $0 <= nearby }.max()
        return AppHideClock(now: max(now, written, started ?? written), steady: steady)
    }

    package func latestRecord(before end: Date, saved: Date?) -> LatestRecord {
        let seen = earlier.filter { $0.lowerBound < end }.map { min($0.upperBound, end) }.max()
        return LatestRecord(
            before: end,
            time: [seen, saved].compactMap { $0 }.max(),
            checked: wall
        )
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
        let moved = now.timeIntervalSince(expected)
        if moved < -Self.jitter || moved > Self.tolerance {
            earlier.append(since...max(since, expected))
            since = now
        }
        wall = now
        steady = instant
    }
}
