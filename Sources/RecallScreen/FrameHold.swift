struct FrameHold<Item> {
    typealias Instant = ContinuousClock.Instant

    static var settle: Duration { .seconds(2) }
    static var lookback: Duration { .seconds(1) }

    var maxItems: Int
    var maxBytes: Int
    private typealias Held = (
        item: Item, at: Instant, earliest: Instant, checkedFrom: Instant?, bytes: Int
    )
    private var items: [Held] = []
    private var dropBefore: Instant?
    private var unaccountedSince: Instant?
    private var lastEvent: Instant?
    private var dropBeforeReason = FrameDrop.settle
    private(set) var drops: [FrameDrop: Int] = [:]

    var dropped: Int { drops.values.reduce(0, +) }

    init(maxItems: Int, maxBytes: Int = .max) {
        self.maxItems = max(1, maxItems)
        self.maxBytes = maxBytes
    }

    var count: Int { items.count }

    var heldTimes: [Instant] { items.map(\.at) }

    func accepts(from time: Instant, checkedFrom: Instant? = nil) -> Bool {
        (unaccountedSince == nil || accounts(for: lastEvent, checkedFrom: checkedFrom))
            && dropBefore.map { time >= $0 } ?? true
    }

    private func accounts(for event: Instant?, checkedFrom: Instant?) -> Bool {
        guard let event, let checkedFrom else { return false }
        return checkedFrom > event
    }

    func count(where isMatch: (Item) -> Bool) -> Int { items.count { isMatch($0.item) } }

    func holds(_ isMatch: (Item) -> Bool) -> Bool {
        items.contains { isMatch($0.item) }
    }

    @discardableResult
    mutating func add(
        _ item: Item,
        capturedAt: Instant,
        pixelsFrom: Instant? = nil,
        checkedFrom: Instant? = nil,
        bytes: Int = 0
    ) -> Bool {
        let earliest = min(pixelsFrom ?? capturedAt, capturedAt)
        let tooEarly = dropBefore.map { earliest < $0 } ?? false
        let unaccounted =
            unaccountedSince.map {
                capturedAt >= $0 && !accounts(for: lastEvent, checkedFrom: checkedFrom)
            } ?? false
        guard !tooEarly, !unaccounted else {
            drops[unaccounted ? .windowAppeared : dropBeforeReason, default: 0] += 1
            return false
        }
        items.append((item, capturedAt, earliest, checkedFrom, bytes))
        var total = items.reduce(0) { $0 + $1.bytes }
        while items.count > maxItems || (total > maxBytes && items.count > 1) {
            total -= items.remove(at: thinningIndex()).bytes
            drops[.holdFull, default: 0] += 1
        }
        return true
    }

    private func thinningIndex() -> Int {
        guard items.count > 2 else { return 0 }
        var closest = 1
        var gap = items[1].at - items[0].at
        for index in 2..<(items.count - 1) where items[index].at - items[index - 1].at < gap {
            closest = index
            gap = items[index].at - items[index - 1].at
        }
        return closest
    }

    mutating func windowAppeared(at time: Instant) {
        let from = time - Self.lookback
        unaccountedSince = min(unaccountedSince ?? from, from)
        lastEvent = max(lastEvent ?? time, time)
        remove(.windowAppeared) { $0.at >= from }
    }

    mutating func surveyFinished(startedAt: Instant, appliedAt: Instant?, tightened: Bool)
        -> [Item]
    {
        var released: [Item] = []
        if tightened {
            raiseDropBefore(to: (appliedAt ?? startedAt) + Self.settle, because: .settle)
        } else {
            released = items.filter { $0.at <= startedAt }.map(\.item)
            items.removeAll { $0.at <= startedAt }
        }
        if let lastEvent, startedAt > lastEvent {
            unaccountedSince = nil
            self.lastEvent = nil
            raiseDropBefore(
                to: appliedAt ?? startedAt,
                because: .windowAppeared,
                sparing: lastEvent
            )
        }
        return released
    }

    mutating func drop(because reason: FrameDrop, where isMatch: (Item) -> Bool) {
        remove(reason) { isMatch($0.item) }
    }

    mutating func dropAll(because reason: FrameDrop) {
        guard !items.isEmpty else { return }
        drops[reason, default: 0] += items.count
        items.removeAll()
    }

    mutating func reset() {
        items.removeAll()
        dropBefore = nil
        unaccountedSince = nil
        lastEvent = nil
    }

    private mutating func raiseDropBefore(
        to time: Instant,
        because reason: FrameDrop,
        sparing event: Instant? = nil
    ) {
        let cutoff = max(dropBefore ?? time, time)
        if cutoff != dropBefore { dropBeforeReason = reason }
        dropBefore = cutoff
        remove(reason) { held in
            guard held.earliest < cutoff else { return false }
            guard let event, let checkedFrom = held.checkedFrom else { return true }
            return checkedFrom <= event
        }
    }

    private mutating func remove(
        _ reason: FrameDrop,
        where test: (Held) -> Bool
    ) {
        let before = items.count
        items.removeAll { test($0) }
        guard items.count < before else { return }
        drops[reason, default: 0] += before - items.count
    }
}
