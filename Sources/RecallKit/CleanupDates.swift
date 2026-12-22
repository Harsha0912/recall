import Foundation
import RecallCore

public struct DateJump: Equatable, Sendable {
    public var days: Int
    public var since: Date
    public var asks: Bool

    public init(days: Int, since: Date, asks: Bool) {
        self.days = days
        self.since = since
        self.asks = asks
    }

    public var line: String {
        let later = "this Mac's date is \(days) days later than Recall expected"
        return asks
            ? "waiting, because \(later). No old recordings are deleted until you confirm the "
                + "date in Settings > Storage."
            : "waiting a day, because \(later). Old recordings are kept until then."
    }

    var spared: DateInterval {
        DateInterval(
            start: since.addingTimeInterval(-Double(days + 1) * CleanupDates.day),
            end: since
        )
    }
}

public final class CleanupDates: @unchecked Sendable {
    public typealias Steady = ContinuousClock.Instant

    public static let fileName = "cleanup-dates.json"

    static let day: TimeInterval = 24 * 60 * 60
    static let allowed: TimeInterval = 2 * day
    static let wait: TimeInterval = day
    static let small: TimeInterval = 60 * 60

    struct Saved: Codable, Equatable {
        var version = 1
        var expected: Date
        var shown: Date?

        var clock: Date { shown ?? expected }
    }

    private struct Seen {
        var expected: Date
        var shown: Date
        var steady: Steady
        var since: Date
        var waited: TimeInterval = 0

        var ahead: TimeInterval { shown.timeIntervalSince(expected) }

        mutating func move(to now: Date, _ instant: Steady) {
            let passed = max(0, (instant - steady) / .seconds(1))
            let moved = now.timeIntervalSince(shown.addingTimeInterval(passed))
            expected.addTimeInterval(passed)
            waited += passed
            if abs(moved) > CleanupDates.small {
                since = now
                waited = 0
            }
            shown = now
            steady = instant
        }

        mutating func trust() {
            expected = shown
            since = shown
            waited = 0
        }
    }

    private let file: URL
    private let lock = NSLock()
    private var launch: (now: Date, steady: Steady)?
    private var seen: Seen?
    private var onDisk: Saved?

    public init(dataDirectory: URL) {
        file = Self.file(in: dataDirectory)
    }

    public func launched(now: Date = Date(), steady: Steady = .now) {
        lock.withLock { if launch == nil { launch = (now, steady) } }
    }

    func check(
        now: Date,
        steady: Steady,
        asksAfter: TimeInterval,
        newestRecording: (_ notAfter: Date) throws -> Date?
    ) throws -> DateJump? {
        try lock.withLock {
            let start = launch ?? (now, steady)
            launch = start
            var next =
                try seen
                ?? Self.first(
                    Self.read(file),
                    now: start.now,
                    steady: start.steady,
                    asksAfter: asksAfter,
                    newestRecording: newestRecording
                )
            next.move(to: now, steady)
            let asks = next.ahead > asksAfter
            if abs(next.ahead) <= Self.small || !asks && next.waited >= Self.wait { next.trust() }
            remember(next, asks: asks)
            guard next.ahead > Self.allowed else { return nil }
            return DateJump(
                days: Int((next.ahead / Self.day).rounded()),
                since: next.since,
                asks: asks
            )
        }
    }

    public func confirm(_ jump: DateJump, now: Date = Date(), steady: Steady = .now) -> Bool {
        lock.withLock {
            guard var next = seen, next.since == jump.since else { return false }
            next.move(to: now, steady)
            guard next.since == jump.since else { return false }
            next.trust()
            remember(next, asks: false)
            return true
        }
    }

    static func unsure(in dataDirectory: URL, now: Date = Date()) -> DateInterval? {
        guard let saved = read(file(in: dataDirectory)),
            now.timeIntervalSince(saved.expected) > allowed
        else { return nil }
        return DateInterval(start: saved.expected.addingTimeInterval(-small), end: now)
    }

    private static func first(
        _ saved: Saved?,
        now: Date,
        steady: Steady,
        asksAfter: TimeInterval,
        newestRecording: (_ notAfter: Date) throws -> Date?
    ) throws -> Seen {
        var saved = saved
        if saved == nil || saved.map({ $0.expected.timeIntervalSince(now) > allowed }) == true {
            let newest = try newestRecording(now)
            if saved == nil { saved = Saved(expected: newest ?? now) }
            if let newest, now.timeIntervalSince(newest) > allowed {
                saved = Saved(expected: newest)
            }
        }
        var expected = saved?.expected ?? now
        if let shown = saved?.shown {
            let off = now.timeIntervalSince(shown)
            if off >= 0, off <= asksAfter + wait {
                expected.addTimeInterval(off)
                return Seen(
                    expected: expected,
                    shown: now,
                    steady: steady,
                    since: shown,
                    waited: off
                )
            }
        }
        if abs(now.timeIntervalSince(expected)) <= allowed { expected = now }
        return Seen(expected: expected, shown: now, steady: steady, since: now)
    }

    private func remember(_ next: Seen, asks: Bool) {
        seen = next
        let back = asks ? 0 : -next.waited
        let saved = Saved(
            expected: next.expected.addingTimeInterval(back),
            shown: next.ahead == 0 ? nil : next.shown.addingTimeInterval(back)
        )
        if let onDisk, (onDisk.shown == nil) == (saved.shown == nil),
            abs(onDisk.expected.timeIntervalSince(saved.expected)) < Self.small,
            abs(onDisk.clock.timeIntervalSince(saved.clock)) < Self.small
        {
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(saved).write(to: file, options: .atomic)
            onDisk = saved
        } catch {
            onDisk = nil
        }
    }

    private static func file(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(fileName)
    }

    private static func read(_ file: URL) -> Saved? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: file)).flatMap { try? decoder.decode(Saved.self, from: $0) }
    }
}

extension RetentionPolicy {
    var asksAfterJump: TimeInterval {
        let shortest = min(videoDays, audioDays, textDays ?? .max)
        return (shortest < 14 ? 3 : 7) * CleanupDates.day
    }
}
