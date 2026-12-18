import Foundation

public struct SteadyCounts: Equatable, Sendable {
    public enum Skip: String, CaseIterable, Sendable {
        case pending, asleep, blank, suspended, stopped
    }

    public enum Failure: String, CaseIterable, Sendable {
        case error, slow, filterChanged, format
    }

    public var slots = 0
    public var stream = 0
    public var snapshots = 0
    public var idle = 0
    public var skipped: [Skip: Int] = [:]
    public var failed: [Failure: Int] = [:]
    public var longestGap: Duration = .zero

    public init() {}

    public var fresh: Int { stream + snapshots }

    public mutating func add(_ other: SteadyCounts) {
        slots += other.slots
        stream += other.stream
        snapshots += other.snapshots
        idle += other.idle
        skipped.merge(other.skipped, uniquingKeysWith: +)
        failed.merge(other.failed, uniquingKeysWith: +)
        longestGap = max(longestGap, other.longestGap)
    }

    public var line: String {
        let gap =
            Double(longestGap.components.seconds)
            + Double(longestGap.components.attoseconds) / 1e18
        var parts = [
            "steady 1/s: \(slots) slots, \(fresh) fresh (\(stream) stream, \(snapshots) filled)",
            "\(idle) idle reports",
        ]
        let skips = Skip.allCases.compactMap { skip in
            skipped[skip].map { "\($0) \(skip.rawValue)" }
        }
        if !skips.isEmpty { parts.append("skipped " + skips.joined(separator: ", ")) }
        let failures = Failure.allCases.compactMap { failure in
            failed[failure].map { "\($0) \(failure.rawValue)" }
        }
        if !failures.isEmpty { parts.append("failed " + failures.joined(separator: ", ")) }
        parts.append("longest gap \(gap.formatted(.number.precision(.fractionLength(1)))) s")
        return parts.joined(separator: ", ")
    }
}

struct SteadyCadence: Sendable {
    typealias Instant = ContinuousClock.Instant

    enum StreamStatus: Sendable {
        case fresh, idle, blank, suspended, stopped, other
    }

    static let period: Duration = .seconds(1)
    static let streamGrace: Duration = .milliseconds(150)
    static let slowest: Duration = .milliseconds(500)

    private let startedAt: Instant
    private(set) var due: Instant
    private var lastFresh: Instant
    private var lastStatus = StreamStatus.other
    private var inFlight: (token: Int, at: Instant)?
    private var tokens = 0
    private var counts = SteadyCounts()

    init(startedAt: Instant) {
        self.startedAt = startedAt
        due = startedAt + Self.period
        lastFresh = startedAt
    }

    mutating func streamReported(_ status: StreamStatus, at now: Instant) {
        lastStatus = status
        switch status {
        case .fresh:
            freshFrame(at: now)
            counts.stream += 1
            due = now + Self.period + Self.streamGrace
        case .idle:
            counts.idle += 1
        case .blank, .suspended, .stopped, .other:
            break
        }
    }

    mutating func tick(at now: Instant, displayAsleep: Bool) -> Int? {
        guard now >= due else { return nil }
        due += Self.period
        if due <= now { due = now + Self.period }
        let status = lastStatus
        lastStatus = .other
        if inFlight != nil { return skip(.pending) }
        if displayAsleep { return skip(.asleep) }
        switch status {
        case .blank: return skip(.blank)
        case .suspended: return skip(.suspended)
        case .stopped: return skip(.stopped)
        case .fresh, .idle, .other: break
        }
        tokens += 1
        inFlight = (tokens, now)
        return tokens
    }

    mutating func snapshotFinished(
        _ token: Int,
        at now: Instant,
        failure: SteadyCounts.Failure?
    ) -> Bool {
        guard let request = inFlight, request.token == token else { return false }
        inFlight = nil
        let outcome = failure ?? (now - request.at > Self.slowest ? .slow : nil)
        if let outcome {
            counts.failed[outcome, default: 0] += 1
            return false
        }
        freshFrame(at: now)
        counts.snapshots += 1
        return true
    }

    func report(at now: Instant) -> SteadyCounts {
        var report = counts
        report.slots = Int((now - startedAt) / Self.period)
        report.longestGap = max(report.longestGap, now - lastFresh)
        return report
    }

    private mutating func skip(_ reason: SteadyCounts.Skip) -> Int? {
        counts.skipped[reason, default: 0] += 1
        return nil
    }

    private mutating func freshFrame(at now: Instant) {
        counts.longestGap = max(counts.longestGap, now - lastFresh)
        lastFresh = now
    }
}
