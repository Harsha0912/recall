import Foundation
import RecallCore

public struct DateJump: Equatable, Sendable {
    public enum Wait: Equatable, Sendable {
        case afterSleep
        case aDay
        case anAnswer
    }

    public var days: Int
    public var since: Date
    public var wait: Wait

    public init(days: Int, since: Date, wait: Wait) {
        self.days = days
        self.since = since
        self.wait = wait
    }

    public var asks: Bool { wait == .anAnswer }

    public var line: String {
        let later = "this Mac's date is \(days) days later than Recall expected"
        return switch wait {
        case .afterSleep:
            "waiting a few minutes, because this Mac slept for \(days) days."
        case .aDay:
            "waiting a day, because \(later). Old recordings are kept until then."
        case .anAnswer:
            "waiting, because \(later). No old recordings are deleted until you confirm the date "
                + "in Settings > Storage."
        }
    }

    public static let onlyWhileOpen = "The Recall app has to be open for the wait to end."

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
    static let settling: TimeInterval = 10 * 60
    static let rested = wait - settling
    static let awake: TimeInterval = 5 * 60
    static let saveEvery: TimeInterval = 9 * 60

    struct Saved: Codable, Equatable {
        var version = 1
        var expected: Date
        var shown: Date?
        var waited: TimeInterval?

        var clock: Date { shown ?? expected }
    }

    private struct Seen {
        var expected: Date
        var shown: Date
        var steady: Steady
        var since: Date
        var waited: TimeInterval = 0
        var slept: (days: TimeInterval, until: Steady)?

        var ahead: TimeInterval { shown.timeIntervalSince(expected) }

        mutating func move(to now: Date, _ instant: Steady) {
            let passed = max(0, (instant - steady) / .seconds(1))
            let moved = now.timeIntervalSince(shown.addingTimeInterval(passed))
            expected.addTimeInterval(passed)
            if waited < CleanupDates.rested {
                waited = min(waited + passed, CleanupDates.rested)
            } else if passed <= CleanupDates.awake {
                waited += passed
            }
            if passed > CleanupDates.allowed {
                slept = (passed, instant + .seconds(CleanupDates.settling))
            }
            if let slept, instant >= slept.until { self.slept = nil }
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
                    newestRecording: newestRecording
                )
            let asked = next.ahead > asksAfter
            next.move(to: now, steady)
            let asks = next.ahead > asksAfter
            if asks || asked { next.waited = 0 }
            if abs(next.ahead) <= Self.small || !asks && next.waited >= Self.wait { next.trust() }
            remember(next, asks: asks)
            func waits(_ time: TimeInterval, for wait: DateJump.Wait) -> DateJump {
                DateJump(days: Int((time / Self.day).rounded()), since: next.since, wait: wait)
            }
            if next.ahead > Self.allowed { return waits(next.ahead, for: asks ? .anAnswer : .aDay) }
            return next.slept.map { waits($0.days, for: .afterSleep) }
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
            if off >= 0, off <= allowed {
                expected.addTimeInterval(off)
                return Seen(
                    expected: expected,
                    shown: now,
                    steady: steady,
                    since: shown,
                    waited: min(max(0, saved?.waited ?? 0) + off, rested)
                )
            }
        }
        if abs(now.timeIntervalSince(expected)) <= allowed { expected = now }
        return Seen(expected: expected, shown: now, steady: steady, since: now)
    }

    private func remember(_ next: Seen, asks: Bool) {
        seen = next
        let differs = abs(next.ahead) > Self.allowed
        let saved = Saved(
            expected: next.expected,
            shown: differs ? next.shown : nil,
            waited: differs && !asks && next.waited > 0 ? next.waited : nil
        )
        if let onDisk, (onDisk.shown == nil) == (saved.shown == nil),
            abs(onDisk.expected.timeIntervalSince(saved.expected)) < Self.saveEvery,
            abs(onDisk.clock.timeIntervalSince(saved.clock)) < Self.saveEvery,
            abs((onDisk.waited ?? 0) - (saved.waited ?? 0)) < Self.saveEvery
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
