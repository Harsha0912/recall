import Foundation

public struct SurveyTimes: Equatable, Sendable {
    public var last: Duration?
    public var longest: Duration?
    public var longestWait: Duration?
    public var runningFor: Duration?
    public var runningPhase: String?

    public init() {}

    public static func seconds(_ duration: Duration) -> String {
        let value =
            Double(duration.components.seconds)
            + Double(duration.components.attoseconds) / 1e18
        return String(format: "%.1f s", value)
    }

    public var summary: String? {
        guard let last, let longest else {
            return stuck.map { "none finished yet, \($0)" }
        }
        var parts = ["last took \(Self.seconds(last))", "longest \(Self.seconds(longest))"]
        if let longestWait {
            parts.append("longest wait for one \(Self.seconds(longestWait))")
        }
        if let stuck { parts.append(stuck) }
        return parts.joined(separator: ", ")
    }

    private var stuck: String? {
        guard let runningFor, runningFor >= SurveyWatch.slow else { return nil }
        let phase = runningPhase.map { " (\($0))" } ?? ""
        return "one running for \(Self.seconds(runningFor))\(phase)"
    }
}

public final class SurveyWatch: @unchecked Sendable {
    public static let slow: Duration = .seconds(3)

    private let lock = NSLock()
    private let name: String
    private let now: @Sendable () -> ContinuousClock.Instant
    private let write: @Sendable (String) -> Void
    private var times = SurveyTimes()
    private var began: ContinuousClock.Instant?
    private var lastBegan: ContinuousClock.Instant?
    private var phaseName: String?
    private var phaseBegan: ContinuousClock.Instant?
    private var phases: [(name: String, took: Duration)] = []

    public init(
        name: String,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        write: @escaping @Sendable (String) -> Void
    ) {
        self.name = name
        self.now = now
        self.write = write
    }

    public var snapshot: SurveyTimes {
        let time = now()
        return lock.withLock {
            var found = times
            if let began {
                found.runningFor = time - began
                found.runningPhase = phaseName
            }
            return found
        }
    }

    public func restart() {
        lock.withLock {
            times = SurveyTimes()
            began = nil
            lastBegan = nil
            phaseName = nil
            phaseBegan = nil
            phases = []
        }
    }

    public func begin(afterWaiting counted: Bool = true) {
        let time = now()
        let line: String? = lock.withLock {
            defer {
                began = time
                lastBegan = time
                phaseName = nil
                phaseBegan = nil
                phases = []
            }
            guard counted, let lastBegan else { return nil }
            let wait = time - lastBegan
            times.longestWait = max(times.longestWait ?? wait, wait)
            guard wait >= Self.slow else { return nil }
            return "\(name) survey: none started for \(SurveyTimes.seconds(wait))"
        }
        if let line { write(line) }
    }

    public func phase(_ next: String) {
        let time = now()
        lock.withLock {
            guard began != nil else { return }
            closePhase(at: time)
            phaseName = next
            phaseBegan = time
        }
    }

    public func finish() {
        let time = now()
        let line: String? = lock.withLock {
            guard let start = began else { return nil }
            closePhase(at: time)
            began = nil
            let took = time - start
            times.last = took
            times.longest = max(times.longest ?? took, took)
            guard took >= Self.slow else { return nil }
            let parts = phases.map { "\($0.name) \(SurveyTimes.seconds($0.took))" }
            let detail = parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))"
            return "\(name) survey took \(SurveyTimes.seconds(took))\(detail)"
        }
        if let line { write(line) }
    }

    private func closePhase(at time: ContinuousClock.Instant) {
        if let phaseName, let phaseBegan {
            phases.append((phaseName, time - phaseBegan))
        }
        phaseName = nil
        phaseBegan = nil
    }
}
