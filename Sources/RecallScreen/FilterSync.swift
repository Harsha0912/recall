import RecallCore

struct FilterSync: Sendable {
    static let retryDelays: [Duration] = [
        .milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15),
    ]
    static let failureNote = "the screen filter could not be updated, retrying"

    enum Outcome: Equatable, Sendable {
        case unchanged
        case adopted
        case applied(tightened: Bool)
        case failed(retryIn: Duration, tightened: Bool)
        case waiting(tightened: Bool)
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
        displays.filter { change(to: target, on: $0) != CaptureFilterPlan.StreamChange.none }
    }

    private func change(to target: CaptureFilterPlan, on display: UInt32)
        -> CaptureFilterPlan.StreamChange
    {
        onDisplay[display].map { target.streamChange(from: $0) } ?? .tightens
    }

    mutating func sync(
        to target: CaptureFilterPlan,
        displays: [UInt32],
        now: ContinuousClock.Instant,
        gate: CaptureGate,
        exclusions: ExclusionList,
        apply: @Sendable (UInt32) async -> Bool
    ) async -> Outcome {
        let generation = gate.generation
        let relabels = agreed.map { target.makesLocalOnly(beyond: $0) } ?? false
        let behind = behind(target, displays: displays)
        guard !behind.isEmpty else {
            for display in displays { onDisplay[display] = target }
            guard isFailing || agreed != target else { return .unchanged }
            let recovered = isFailing
            succeed(target, gate: gate, exclusions: exclusions)
            return recovered || relabels ? .applied(tightened: relabels) : .adopted
        }
        let tightening =
            relabels || behind.contains { change(to: target, on: $0) == .tightens }
        if tightening {
            gate.filterChanging()
        }
        if let retryAt, now < retryAt {
            return .waiting(tightened: tightening)
        }
        if !tightening {
            gate.filterApplied(target, exclusions: exclusions)
            agreed = target
        }
        for display in behind {
            if await apply(display) { onDisplay[display] = target }
        }
        guard self.behind(target, displays: displays).isEmpty else {
            let delay = Self.retryDelays[min(failures, Self.retryDelays.count - 1)]
            failures += 1
            retryAt = now + delay
            if tightening { agreed = nil }
            return .failed(retryIn: delay, tightened: tightening)
        }
        succeed(target, gate: gate, exclusions: exclusions, generation: generation)
        return .applied(tightened: tightening)
    }

    private mutating func succeed(
        _ target: CaptureFilterPlan,
        gate: CaptureGate,
        exclusions: ExclusionList,
        generation: Int? = nil
    ) {
        gate.filterApplied(target, exclusions: exclusions, generation: generation)
        agreed = target
        failures = 0
        retryAt = nil
    }
}
