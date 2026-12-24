import Foundation
import RecallCore
import Testing

@testable import RecallServer
@testable import RecallStorage

private func workToCheckTheNewestScreen(after earlier: Int) throws -> Int {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    func screen(_ index: Int) -> Moment {
        Moment(
            timestamp: Date(timeIntervalSince1970: 1_800_000_000 + Double(index)),
            appName: "Notes",
            bundleID: "com.example.notes",
            windowTitle: "Page",
            text: "ledger",
            source: .accessibility
        )
    }
    let newest = screen(earlier)
    try database.inTransaction {
        for index in 0..<earlier { try database.moments.insert(screen(index)) }
        try database.moments.insert(newest)
    }
    let shared = database.hiding(ShareFilter(bundleIDs: ["com.example.vault"]))
    var work = 0
    let current = try database.database.whileWanted({ work += 1 }) {
        try AskTool.current(.screen(newest), in: shared)
    }
    guard case .screen(let found) = current else {
        Issue.record("The newest screen was not found.")
        return work
    }
    #expect(found == newest)
    return work
}

@Test func theLastCheckOfAScreenDoesNotGrowWithTheHistory() throws {
    let short = try workToCheckTheNewestScreen(after: 10)
    let long = try workToCheckTheNewestScreen(after: 3_000)
    #expect(long == short)
}
