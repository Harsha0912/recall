import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let start = Date(timeIntervalSince1970: 1_799_999_000)
private let end = Date(timeIntervalSince1970: 1_800_001_000)

private func seeded() throws -> RecallDatabase {
    let database = try TempDatabase().openDatabase()
    try database.moments.insert(makeMoment("ledger garden", title: "Garden"))
    try database.moments.insert(
        makeMoment("ledger vault", app: "Vault", bundleID: "com.example.Vault", title: "Vault")
    )
    try database.moments.insert(
        makeMoment(
            "ledger bank",
            app: "Safari",
            bundleID: "com.apple.Safari",
            title: "Bank",
            url: "https://www.bank.example/statement"
        )
    )
    return database
}

private let filter = ShareFilter(bundleIDs: ["com.example.Vault"], hosts: ["bank.example"])

@Test func everyMomentReadLeavesOutHiddenAppsAndSites() throws {
    let database = try seeded()
    let shared = database.hiding(filter).moments

    #expect(try shared.search("ledger").map(\.moment.windowTitle) == ["Garden"])
    #expect(try shared.search("led*").map(\.moment.windowTitle) == ["Garden"])
    #expect(try shared.search("ledger", app: "Vault").isEmpty)
    #expect(try shared.moments(from: start, to: end).map(\.windowTitle) == ["Garden"])
    #expect(
        try shared.recentMoments(from: start, to: end, limit: 10).map(\.windowTitle) == ["Garden"]
    )
    #expect(try shared.newestMoments(since: start, limit: 10).map(\.windowTitle) == ["Garden"])
    #expect(try shared.moments(rowIDs: Array(1...10)).values.map(\.windowTitle) == ["Garden"])
    #expect(try shared.windowVisits(from: start, to: end, limit: 10).map(\.app) == ["Notes"])
    #expect(try shared.pageAddresses(from: start, to: end, limit: 10).isEmpty)
    #expect(try shared.appNames(limit: 10) == ["Notes"])
    #expect(try shared.appCount(from: start, to: end) == 1)
}

@Test func theUnfilteredStoreStillSeesEverything() throws {
    let database = try seeded()
    _ = database.hiding(filter)

    #expect(try database.moments.search("ledger").count == 3)
    #expect(try database.moments.moments(from: start, to: end).count == 3)
    #expect(try database.hiding(ShareFilter()).moments.search("ledger").count == 3)
}

@Test func aQuoteInAHiddenEntryCannotBreakTheQuery() throws {
    let database = try seeded()
    let quoted = ShareFilter(bundleIDs: ["com.example.Vault' OR '1'='1"], hosts: ["x'); --"])

    #expect(try database.hiding(quoted).moments.search("ledger").count == 3)
}
