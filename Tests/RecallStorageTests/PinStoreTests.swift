import Foundation
import RecallCore
import Testing

@testable import RecallStorage

@Test func pinsListNewestFirstWithTheirOptionalFields() throws {
    let database = try TempDatabase().openDatabase()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let older = try database.pins.insert(
        Pin(time: start, app: "Safari", title: "Docs", url: "https://example.com")
    )
    try database.pins.insert(
        Pin(time: start.addingTimeInterval(60), app: "Notes", title: "Plan", note: "read later")
    )

    let pins = try database.pins.newest()

    #expect(pins.map(\.title) == ["Plan", "Docs"])
    #expect(pins.last == older)
    #expect(pins.first?.url == nil)
    #expect(pins.first?.note == "read later")
    #expect(try database.pins.newest(limit: 1).map(\.title) == ["Plan"])
}

@Test func deletingRecentRecordsRemovesPinsInTheRangeOnly() throws {
    let database = try TempDatabase().openDatabase()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    try database.pins.insert(Pin(time: start, app: "Notes", title: "Old"))
    try database.pins.insert(Pin(time: start.addingTimeInterval(600), app: "Notes", title: "New"))

    _ = try database.deleteRecords(from: start.addingTimeInterval(300), to: .distantFuture)

    #expect(try database.pins.newest().map(\.title) == ["Old"])
}

@Test func pinsKeepTheirBundleIDAndTheHidingViewLeavesOutHiddenOnes() throws {
    let database = try TempDatabase().openDatabase()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let saved = try database.pins.insert(
        Pin(time: start, app: "Safari", bundleID: "com.apple.Safari", title: "Docs")
    )
    try database.pins.insert(Pin(time: start.addingTimeInterval(60), app: "Notes", title: "Old"))

    #expect(try database.pins.newest().last == saved)
    #expect(try database.pins.newest(from: start.addingTimeInterval(1)).map(\.title) == ["Old"])

    let sitesOnly = database.hiding(ShareFilter(hosts: ["bank.example"])).pins
    #expect(try sitesOnly.newest(limit: 1).map(\.title) == ["Old"])

    let apps = database.hiding(ShareFilter(bundleIDs: ["com.example.Vault"])).pins
    #expect(try apps.newest(limit: 1).map(\.title) == ["Docs"])
}
