import RecallCore

struct FilterSync: Sendable {
    static let retryDelays: [Duration] = [
        .milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15),
    ]
    static let failureNote = "the screen filter could not be updated, retrying"

    enum Outcome: Equatable, Sendable {
        case unchanged
        case applied
        case failed(retryIn: Duration)
        case waiting
    }

    private(set) var onDisplay: [UInt32: CaptureFilterPlan] = [:]
    private(set) var failures = 0
    private(set) var retryAt: ContinuousClock.Instant?
    private(set) var agreed: CaptureFilterPlan?

    var note: String? { failures > 0 ? Self.failureNote : nil }

    var isFailing: Bool { failures > 0 }

    mutating func started(on displays: [UInt32], plan: CaptureFilterPlan) {
        onDisplay = Dictionary(uniqueKeysWithValues: displays.map { ($0, plan) })
        agreed = plan
        failures = 0
        retryAt = nil
    }

    mutating func reset() {
        self = FilterSync()
    }

    func behind(_ target: CaptureFilterPlan, displays: [UInt32]) -> [UInt32] {
        displays.filter { onDisplay[$0] != target }
    }

    mutating func sync(
        to target: CaptureFilterPlan,
        displays: [UInt32],
        now: ContinuousClock.Instant,
        gate: CaptureGate,
        exclusions: ExclusionList,
        apply: @Sendable (UInt32) async -> Bool
    ) async -> Outcome {
        let behind = behind(target, displays: displays)
        guard !behind.isEmpty else {
            guard isFailing || agreed != target else { return .unchanged }
            succeed(target, gate: gate, exclusions: exclusions)
            return .applied
        }
        gate.filterChanging()
        if let retryAt, now < retryAt {
            return .waiting
        }
        for display in behind {
            if await apply(display) { onDisplay[display] = target }
        }
        guard self.behind(target, displays: displays).isEmpty else {
            let delay = Self.retryDelays[min(failures, Self.retryDelays.count - 1)]
            failures += 1
            retryAt = now + delay
            agreed = nil
            return .failed(retryIn: delay)
        }
        succeed(target, gate: gate, exclusions: exclusions)
        return .applied
    }

    private mutating func succeed(
        _ target: CaptureFilterPlan,
        gate: CaptureGate,
        exclusions: ExclusionList
    ) {
        gate.filterApplied(target, exclusions: exclusions)
        agreed = target
        failures = 0
        retryAt = nil
    }
}
