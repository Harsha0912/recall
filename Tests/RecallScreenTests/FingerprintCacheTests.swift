import Foundation
import Testing

@testable import RecallScreen

private func fingerprint(_ number: Int) -> String {
    "fingerprint-\(number)"
}

@discardableResult
private func fill(_ cache: inout FingerprintCache, _ count: Int) -> [UUID] {
    var ids: [UUID] = []
    for number in 0..<count {
        let id = UUID()
        ids.append(id)
        cache.insert(fingerprint(number), momentID: id)
    }
    return ids
}

@Test func cacheHitReturnsTheSavedMoment() {
    var cache = FingerprintCache()
    let id = UUID()
    cache.insert("screen-a", momentID: id)
    #expect(cache.lookUp("screen-a") == id)
}

@Test func cacheMissReturnsNothing() {
    var cache = FingerprintCache()
    cache.insert("screen-a", momentID: UUID())
    #expect(cache.lookUp("screen-b") == nil)
    #expect(cache.count == 1)
}

@Test func emptyCacheMisses() {
    var cache = FingerprintCache()
    #expect(cache.lookUp("screen-a") == nil)
    #expect(cache.count == 0)
}

@Test func cacheHoldsSixtyFourByDefault() {
    var cache = FingerprintCache()
    fill(&cache, 64)
    #expect(FingerprintCache.defaultCapacity == 64)
    #expect(cache.count == 64)
}

@Test func sixtyFifthInsertEvictsTheOldest() {
    var cache = FingerprintCache()
    let ids = fill(&cache, 65)
    #expect(cache.count == 64)
    #expect(cache.lookUp(fingerprint(0)) == nil)
    #expect(cache.lookUp(fingerprint(1)) == ids[1])
    #expect(cache.lookUp(fingerprint(64)) == ids[64])
}

@Test func hitRefreshesRecency() {
    var cache = FingerprintCache()
    let ids = fill(&cache, 64)
    #expect(cache.lookUp(fingerprint(0)) == ids[0])
    cache.insert(fingerprint(64), momentID: UUID())
    #expect(cache.count == 64)
    #expect(cache.lookUp(fingerprint(1)) == nil)
    #expect(cache.lookUp(fingerprint(0)) == ids[0])
}

@Test func missDoesNotChangeOrder() {
    var cache = FingerprintCache()
    fill(&cache, 3)
    _ = cache.lookUp("absent")
    #expect(cache.fingerprintsOldestFirst == [fingerprint(0), fingerprint(1), fingerprint(2)])
}

@Test func reinsertingReplacesTheMomentAndRefreshesRecency() {
    var cache = FingerprintCache()
    fill(&cache, 3)
    let newer = UUID()
    cache.insert(fingerprint(0), momentID: newer)
    #expect(cache.count == 3)
    #expect(cache.fingerprintsOldestFirst == [fingerprint(1), fingerprint(2), fingerprint(0)])
    #expect(cache.lookUp(fingerprint(0)) == newer)
}

@Test func capacityBelowOneHoldsOne() {
    var cache = FingerprintCache(capacity: 0)
    let id = UUID()
    cache.insert("screen-a", momentID: UUID())
    cache.insert("screen-b", momentID: id)
    #expect(cache.capacity == 1)
    #expect(cache.lookUp("screen-a") == nil)
    #expect(cache.lookUp("screen-b") == id)
}

@Test func removeAllEmptiesTheCache() {
    var cache = FingerprintCache()
    fill(&cache, 5)
    cache.removeAll()
    #expect(cache.count == 0)
    #expect(cache.lookUp(fingerprint(0)) == nil)
}
