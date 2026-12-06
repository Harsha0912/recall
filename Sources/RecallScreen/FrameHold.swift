struct FrameHold<Item> {
    typealias Instant = ContinuousClock.Instant

    static var settle: Duration { .seconds(2) }
    static var lookback: Duration { .seconds(1) }

    var maxItems: Int
    var maxBytes: Int
    private var items: [(item: Item, at: Instant, bytes: Int)] = []
    private var dropBefore: Instant?
    private var unaccountedSince: Instant?
    private var lastEvent: Instant?
    private(set) var dropped = 0

    init(maxItems: Int, maxBytes: Int = .max) {
        self.maxItems = max(1, maxItems)
        self.maxBytes = maxBytes
    }

    var count: Int { items.count }

    var heldTimes: [Instant] { items.map(\.at) }

    mutating func add(_ item: Item, capturedAt: Instant, bytes: Int = 0) {
        let tooEarly = dropBefore.map { capturedAt < $0 } ?? false
        let unaccounted = unaccountedSince.map { capturedAt >= $0 } ?? false
        guard !tooEarly, !unaccounted else {
            dropped += 1
            return
        }
        items.append((item, capturedAt, bytes))
        var total = items.reduce(0) { $0 + $1.bytes }
        while items.count > maxItems || (total > maxBytes && items.count > 1) {
            total -= items.removeFirst().bytes
            dropped += 1
        }
    }

    mutating func windowAppeared(at time: Instant) {
        let from = time - Self.lookback
        unaccountedSince = min(unaccountedSince ?? from, from)
        lastEvent = max(lastEvent ?? time, time)
        remove { $0 >= from }
    }

    mutating func surveyFinished(startedAt: Instant, appliedAt: Instant?, tightened: Bool)
        -> [Item]
    {
        var released: [Item] = []
        if tightened {
            raiseDropBefore(to: (appliedAt ?? startedAt) + Self.settle)
        } else {
            released = items.filter { $0.at <= startedAt }.map(\.item)
            items.removeAll { $0.at <= startedAt }
        }
        if let lastEvent, startedAt > lastEvent {
            unaccountedSince = nil
            self.lastEvent = nil
            raiseDropBefore(to: appliedAt ?? startedAt)
        }
        return released
    }

    mutating func dropAll() {
        dropped += items.count
        items.removeAll()
    }

    mutating func reset() {
        items.removeAll()
        dropBefore = nil
        unaccountedSince = nil
        lastEvent = nil
    }

    private mutating func raiseDropBefore(to time: Instant) {
        let cutoff = max(dropBefore ?? time, time)
        dropBefore = cutoff
        remove { $0 < cutoff }
    }

    private mutating func remove(where test: (Instant) -> Bool) {
        let before = items.count
        items.removeAll { test($0.at) }
        dropped += before - items.count
    }
}
