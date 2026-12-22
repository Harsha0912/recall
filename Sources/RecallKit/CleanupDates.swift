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
        let jumped = "This Mac's date jumped ahead by \(days) days."
        return asks
            ? "waiting. \(jumped) No old recordings are deleted until you confirm the date in "
                + "Settings > Storage."
            : "waiting a day. \(jumped) Old recordings are kept until then."
    }

    var spared: DateInterval {
        DateInterval(
            start: since.addingTimeInterval(-Double(days + 1) * CleanupDates.day),
            end: since
        )
    }
}

public final class CleanupDates: @unchecked Sendable {
    public static let fileName = "cleanup-dates.json"
    public static let checkInterval: TimeInterval = 60

    static let day: TimeInterval = 24 * 60 * 60
    static let jump: TimeInterval = 2 * day
    static let wait: TimeInterval = day
    static let saveEvery: TimeInterval = 60 * 60

    struct Saved: Codable, Equatable {
        var version = 1
        var lastSeen: Date
        var waitingSince: Date?
    }

    private let file: URL
    private let lock = NSLock()
    private var dates: Saved?
    private var onDisk: Saved?
    private var lastCheck: Date?

    public init(dataDirectory: URL) {
        file = dataDirectory.appendingPathComponent(Self.fileName)
    }

    func check(
        now: Date,
        asksAfter: TimeInterval,
        newestRecording: (_ notAfter: Date) throws -> Date?,
        losesPins: () throws -> Bool
    ) throws -> DateJump? {
        try lock.withLock {
            var next = try dates ?? read() ?? Saved(lastSeen: newestRecording(now) ?? now)
            if let since = next.waitingSince {
                let passed = lastCheck.map { now.timeIntervalSince($0) } ?? 0
                if now < since || abs(passed) > Self.jump {
                    next.waitingSince = nil
                } else {
                    next.lastSeen.addTimeInterval(max(0, passed))
                }
            }
            if next.lastSeen.timeIntervalSince(now) > Self.jump {
                next = Saved(lastSeen: try newestRecording(now) ?? now)
            }
            let ahead = now.timeIntervalSince(next.lastSeen)
            guard ahead > Self.jump else {
                remember(Saved(lastSeen: now), at: now)
                return nil
            }
            let since = next.waitingSince ?? now
            next.waitingSince = since
            let asks = try ahead > asksAfter || losesPins()
            if !asks, now.timeIntervalSince(since) >= Self.wait {
                remember(Saved(lastSeen: now), at: now)
                return nil
            }
            remember(next, at: now)
            return DateJump(days: Int((ahead / Self.day).rounded()), since: since, asks: asks)
        }
    }

    public func confirm(_ jump: DateJump, now: Date = Date()) -> Bool {
        lock.withLock {
            guard dates?.waitingSince == jump.since, let lastCheck,
                abs(now.timeIntervalSince(lastCheck)) <= Self.jump
            else { return false }
            remember(Saved(lastSeen: now), at: now)
            return true
        }
    }

    private func remember(_ next: Saved, at now: Date) {
        dates = next
        lastCheck = now
        if let onDisk, onDisk.waitingSince == next.waitingSince,
            abs(onDisk.lastSeen.timeIntervalSince(next.lastSeen)) < Self.saveEvery
        {
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(next).write(to: file, options: .atomic)
            onDisk = next
        } catch {
            onDisk = nil
        }
    }

    private func read() -> Saved? {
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
