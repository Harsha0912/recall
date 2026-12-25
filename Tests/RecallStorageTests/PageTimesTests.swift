import Foundation
import RecallCore
import RecallStorage
import Testing

private struct Pages {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-page-times-\(UUID().uuidString)")
    let database: RecallDatabase
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    }

    func clean() { try? FileManager.default.removeItem(at: folder) }

    @discardableResult
    func add(
        _ offset: TimeInterval,
        updated: TimeInterval? = nil,
        bundleID: String = "test.notes"
    ) throws -> Moment {
        let moment = Moment(
            timestamp: start.addingTimeInterval(offset),
            appName: "Synthetic",
            bundleID: bundleID,
            windowTitle: "Page",
            text: "Synthetic text",
            source: .accessibility,
            updatedAt: updated.map { start.addingTimeInterval($0) }
        )
        try database.moments.insert(moment)
        return moment
    }

    func times(of page: Moment, in store: MomentStore) throws -> [TimeInterval?] {
        let times = try store.pageTimes(
            of: page.id,
            from: page.timestamp,
            to: page.timestamp.addingTimeInterval(15)
        )
        return [times.lastChange, times.next].map { $0?.timeIntervalSince(start) }
    }
}

@Test func theNextPageIsTheFirstOneThatBeginsInTheRange() throws {
    let pages = try Pages()
    defer { pages.clean() }
    try pages.add(-20, updated: 30)
    let page = try pages.add(0, updated: 4)
    try pages.add(15)
    #expect(try pages.times(of: page, in: pages.database.moments) == [4, nil])

    try pages.add(9)
    try pages.add(6)
    try pages.add(3, bundleID: OwnApp.bundleID)
    #expect(try pages.times(of: page, in: pages.database.moments) == [4, 6])
}

@Test func aHiddenOrEmptiedNextPageCountsWhateverTheStoreLeavesOut() throws {
    let pages = try Pages()
    defer { pages.clean() }
    let page = try pages.add(0)
    try pages.add(8, bundleID: "test.vault")
    let hiding = pages.database.hiding(ShareFilter(bundleIDs: ["test.vault"])).moments
    #expect(try pages.times(of: page, in: hiding) == [nil, 8])

    var emptied = try pages.add(6)
    emptied.windowTitle = ""
    emptied.text = ""
    try pages.database.moments.update(emptied)
    #expect(try pages.times(of: page, in: hiding) == [nil, 6])
    #expect(try pages.times(of: page, in: pages.database.moments) == [nil, 6])
}
