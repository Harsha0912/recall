struct FilterWay: Sendable {
    typealias Instant = ContinuousClock.Instant

    static let firstWait: Duration = .seconds(60)
    static let longestWait: Duration = .seconds(1_800)
    static let mostMisses = 3

    private(set) var isWanted = false
    private(set) var childWindows = true
    private var wait = Self.firstWait
    private var couldNameSince: Instant?
    private var namedSince: Instant?
    private var misses = 0
    private var isTrying = false

    var namesWindows: Bool { isWanted && !childWindows }

    mutating func wants(_ wanted: Bool) {
        if !wanted { self = FilterWay() }
        isWanted = wanted
    }

    mutating func started(with plan: CaptureFilterPlan, at time: Instant) {
        childWindows = !plan.isWindowByWindow
        if childWindows, isTrying { waitLonger() }
        isTrying = false
        misses = 0
        couldNameSince = nil
        namedSince = childWindows ? nil : time
    }

    mutating func startsOver(
        after plan: CaptureFilterPlan,
        owners: [UInt32: Int32],
        at time: Instant
    ) -> Bool {
        guard isWanted else { return false }
        guard childWindows else { return leavesNaming(plan, at: time) }
        guard plan.couldNameWindows(owners: owners) else {
            couldNameSince = nil
            return false
        }
        let since = couldNameSince ?? time
        couldNameSince = since
        isTrying = time - since >= wait
        return isTrying
    }

    private mutating func leavesNaming(_ plan: CaptureFilterPlan, at time: Instant) -> Bool {
        guard !plan.fits(childWindows: false) else {
            misses = 0
            return false
        }
        misses += 1
        guard misses >= Self.mostMisses else { return false }
        if let namedSince, time - namedSince >= Self.longestWait { wait = Self.firstWait }
        waitLonger()
        return true
    }

    private mutating func waitLonger() {
        wait = min(wait * 2, Self.longestWait)
    }
}
