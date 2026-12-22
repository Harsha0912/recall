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

    private struct Unconfirmed: Sendable {
        var processes: Set<Int32>
        var excluded: Set<UInt32>
        var restricted: Set<UInt32>
        var waitingForPrivacy: Bool
        var ownWindows: Set<UInt32>

        init(_ plan: CaptureFilterPlan, tightening: Bool, previous: Unconfirmed?) {
            processes = plan.streamProcessIDs
            excluded = plan.exceptedWindowIDs
            restricted = excluded.union(plan.localOnlyBrowserWindows.keys)
            waitingForPrivacy = tightening
            ownWindows = Set(plan.ownWindows.keys)
            if let previous {
                processes.formUnion(previous.processes)
                excluded.formIntersection(previous.excluded)
                restricted.formIntersection(previous.restricted)
                ownWindows.formUnion(previous.ownWindows)
                waitingForPrivacy = waitingForPrivacy || previous.waitingForPrivacy
            }
        }

        func requiresHold(for plan: CaptureFilterPlan) -> Bool {
            waitingForPrivacy || !plan.leftOutProcessIDs.isDisjoint(with: processes)
                || !plan.exceptedWindowIDs.isSubset(of: excluded)
                || !restricted.isSuperset(of: plan.localOnlyBrowserWindows.keys)
                || !ownWindows.isSubset(of: plan.ownWindows.keys)
        }
    }

    private(set) var onDisplay: [UInt32: CaptureFilterPlan] = [:]
    private var unconfirmed: [UInt32: Unconfirmed] = [:]
    private var owners: [UInt32: [UInt32: Int32]] = [:]
    private var uncertain: Set<UInt32> = []
    private var named: [UInt32: Set<Int32>] = [:]
    private var inUse: [UInt32: [CaptureFilterPlan]] = [:]
    private(set) var failures = 0
    private(set) var retryAt: ContinuousClock.Instant?
    private(set) var agreed: CaptureFilterPlan?

    var note: String? { failures > 0 ? Self.failureNote : nil }

    var isFailing: Bool { failures > 0 }

    mutating func started(on displays: [UInt32], plan: CaptureFilterPlan) {
        onDisplay = Dictionary(uniqueKeysWithValues: displays.map { ($0, plan) })
        unconfirmed = [:]
        owners = [:]
        uncertain = []
        named = onDisplay.mapValues(\.streamProcessIDs)
        inUse = onDisplay.mapValues { [$0] }
        agreed = plan
        failures = 0
        retryAt = nil
    }

    mutating func reset() {
        self = FilterSync()
    }

    func behind(
        _ target: CaptureFilterPlan,
        displays: [UInt32],
        listed: [UInt32: Int32] = [:]
    ) -> [UInt32] {
        displays.filter {
            change(to: target, on: $0, listed: listed) != CaptureFilterPlan.StreamChange.none
        }
    }

    private func change(
        to target: CaptureFilterPlan,
        on display: UInt32,
        listed: [UInt32: Int32]
    ) -> CaptureFilterPlan.StreamChange {
        guard let shown = onDisplay[display] else { return .tightens }
        if namesWindows(target, on: display) {
            return namedChange(to: target, on: display, listed: listed)
        }
        let known = owners[display] ?? [:]
        let changedHands = shown.exceptedWindowIDs.contains {
            guard let owner = known[$0], let now = listed[$0], now != ScreenWindow.noOwner else {
                return false
            }
            return owner != now
        }
        let inUse = named[display] ?? []
        guard !changedHands, inUse.isDisjoint(with: target.leftOutProcessIDs) else {
            return .tightens
        }
        let change = keepingClosed(target, on: display, listed: listed).streamChange(from: shown)
        guard let pending = unconfirmed[display] else { return change }
        if pending.requiresHold(for: target) { return .tightens }
        return change == .none ? .refreshesEvidence : change
    }

    private func namesWindows(_ target: CaptureFilterPlan, on display: UInt32) -> Bool {
        target.isWindowByWindow || (inUse[display] ?? []).contains(where: \.isWindowByWindow)
    }

    private func namedChange(
        to target: CaptureFilterPlan,
        on display: UInt32,
        listed: [UInt32: Int32]
    ) -> CaptureFilterPlan.StreamChange {
        let filters = inUse[display] ?? []
        let changes = filters.map { filter in
            let changedHands = filter.shownWindows.contains { window, owner in
                listed[window].map { $0 != owner } ?? false
            }
            return changedHands
                ? .tightens
                : target.keepingClosed(shownBy: filter, listed: listed).streamChange(from: filter)
        }
        if filters.isEmpty || changes.contains(.tightens) { return .tightens }
        if changes.contains(.widens) { return .widens }
        return filters.count > 1 || changes.contains(.refreshesEvidence)
            ? .refreshesEvidence : .none
    }

    private mutating func sending(
        _ target: CaptureFilterPlan,
        to display: UInt32,
        gate: CaptureGate,
        generation: Int
    ) {
        let filters = inUse[display] ?? []
        let isKnown = filters.contains {
            $0.contents == target.contents && $0.shownWindows == target.shownWindows
        }
        inUse[display] = isKnown || !filters.isEmpty ? filters : [target]
        gate.streamMayShow(inUse[display] ?? [], on: display, generation: generation)
    }

    private func keepingClosed(
        _ target: CaptureFilterPlan,
        on display: UInt32,
        listed: [UInt32: Int32]
    ) -> CaptureFilterPlan {
        guard !listed.isEmpty, !uncertain.contains(display), let shown = onDisplay[display] else {
            return target
        }
        let known = owners[display] ?? [:]
        var kept = target
        kept.exceptedWindowIDs.formUnion(
            shown.exceptedWindowIDs.filter { window in
                guard listed[window] == nil, let owner = known[window] else { return false }
                return target.streamProcessIDs.contains(owner)
            }
        )
        return kept
    }

    private mutating func learnOwners(on displays: [UInt32], listed: [UInt32: Int32]) {
        for display in displays {
            let known = owners[display] ?? [:]
            let leftOut = onDisplay[display]?.exceptedWindowIDs ?? []
            owners[display] = leftOut.reduce(into: [:]) { found, window in
                let now = listed[window].flatMap { $0 == ScreenWindow.noOwner ? nil : $0 }
                found[window] = known[window] ?? now
            }
        }
    }

    mutating func sync(
        to target: CaptureFilterPlan,
        displays: [UInt32],
        listed: [UInt32: Int32] = [:],
        now: ContinuousClock.Instant,
        gate: CaptureGate,
        exclusions: ExclusionList,
        apply: @Sendable (UInt32) async -> Bool
    ) async -> Outcome {
        let generation = gate.generation
        let relabels = agreed.map { target.makesLocalOnly(beyond: $0) } ?? false
        let behind = behind(target, displays: displays, listed: listed)
        guard !behind.isEmpty else {
            for display in displays where !namesWindows(target, on: display) {
                onDisplay[display] = keepingClosed(target, on: display, listed: listed)
            }
            learnOwners(on: displays, listed: listed)
            guard isFailing || agreed != target else { return .unchanged }
            let recovered = isFailing
            succeed(target, gate: gate, exclusions: exclusions)
            return recovered || relabels ? .applied(tightened: relabels) : .adopted
        }
        let reopens =
            isFailing && agreed == nil && displays.contains { namesWindows(target, on: $0) }
        let tightening =
            relabels || reopens
            || behind.contains { change(to: target, on: $0, listed: listed) == .tightens }
        if tightening {
            gate.filterChanging()
        }
        if let retryAt, now < retryAt {
            return .waiting(tightened: tightening)
        }
        for display in behind {
            sending(target, to: display, gate: gate, generation: generation)
        }
        if !tightening {
            gate.filterApplied(target, exclusions: exclusions)
            agreed = target
        }
        for display in behind {
            if await apply(display) {
                onDisplay[display] = target
                inUse[display] = [target]
                gate.streamShows(
                    target,
                    on: display,
                    keepingLast: false,
                    generation: generation
                )
                unconfirmed[display] = nil
                owners[display] = nil
                uncertain.remove(display)
                named[display] = target.streamProcessIDs
            } else {
                uncertain.insert(display)
                named[display, default: []].formUnion(target.streamProcessIDs)
                guard target.recordingEvidence else { continue }
                unconfirmed[display] = Unconfirmed(
                    target,
                    tightening: tightening,
                    previous: unconfirmed[display]
                )
            }
        }
        learnOwners(on: displays, listed: listed)
        guard self.behind(target, displays: displays, listed: listed).isEmpty else {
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
