import Foundation

struct FrameHold<Item> {
    static var settle: TimeInterval { 2 }
    static var lookback: TimeInterval { 1 }

    var maxItems: Int
    var maxBytes: Int
    private var items: [(item: Item, at: Date, bytes: Int)] = []
    private var dropBefore = Date.distantPast
    private var unaccountedSince: Date?
    private var lastEvent: Date?
    private(set) var dropped = 0

    init(maxItems: Int, maxBytes: Int = .max) {
        self.maxItems = max(1, maxItems)
        self.maxBytes = maxBytes
    }

    var count: Int { items.count }

    var heldTimes: [Date] { items.map(\.at) }

    mutating func add(_ item: Item, capturedAt: Date, bytes: Int = 0) {
        guard capturedAt >= dropBefore, capturedAt < (unaccountedSince ?? .distantFuture) else {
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

    mutating func windowAppeared(at time: Date) {
        let from = time.addingTimeInterval(-Self.lookback)
        unaccountedSince = min(unaccountedSince ?? from, from)
        lastEvent = max(lastEvent ?? time, time)
        remove { $0 >= from }
    }

    mutating func surveyFinished(startedAt: Date, appliedAt: Date?, tightened: Bool) -> [Item] {
        var released: [Item] = []
        if tightened {
            let cutoff = max(dropBefore, (appliedAt ?? startedAt).addingTimeInterval(Self.settle))
            dropBefore = cutoff
            remove { $0 < cutoff }
        } else {
            released = items.filter { $0.at <= startedAt }.map(\.item)
            items.removeAll { $0.at <= startedAt }
        }
        if let lastEvent, startedAt > lastEvent {
            let cutoff = max(dropBefore, appliedAt ?? startedAt)
            dropBefore = cutoff
            unaccountedSince = nil
            self.lastEvent = nil
            remove { $0 < cutoff }
        }
        return released
    }

    mutating func dropAll() {
        dropped += items.count
        items.removeAll()
    }

    mutating func reset() {
        items.removeAll()
        dropBefore = .distantPast
        unaccountedSince = nil
        lastEvent = nil
    }

    private mutating func remove(where test: (Date) -> Bool) {
        let before = items.count
        items.removeAll { test($0.at) }
        dropped += before - items.count
    }
}
