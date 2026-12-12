import Foundation
import RecallCore
import RecallStorage
import Testing

private func makeHome() throws -> URL {
    let home = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    return home
}

private func touch(_ url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data().write(to: url)
}

private func support(_ home: URL) -> String {
    home.appendingPathComponent("Library/Application Support/Recall").path
}

@Test func aNewInstallUsesApplicationSupport() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(at: home) }

    #expect(RecallConfig.defaultDataDirectory(home: home).path == support(home))
}

@Test func anExistingHistoryInTheOldFolderKeepsBeingUsed() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(at: home) }
    try touch(home.appendingPathComponent("Recall/recall.db"))

    #expect(
        RecallConfig.defaultDataDirectory(home: home).path
            == home.appendingPathComponent("Recall").path
    )
}

@Test func aCodeCheckoutAtTheOldFolderIsNeverTheDataFolder() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(at: home) }
    try touch(home.appendingPathComponent("Recall/recall.db"))
    try touch(home.appendingPathComponent("Recall/.git/HEAD"))

    #expect(RecallConfig.defaultDataDirectory(home: home).path == support(home))
}

@Test func anEmptyNewFolderDoesNotHideTheOldHistory() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(at: home) }
    try touch(home.appendingPathComponent("Recall/recall.db"))
    try FileManager.default.createDirectory(
        atPath: support(home),
        withIntermediateDirectories: true
    )

    #expect(
        RecallConfig.defaultDataDirectory(home: home).path
            == home.appendingPathComponent("Recall").path
    )
}

@Test func onceTheNewFolderHoldsADatabaseItWins() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(at: home) }
    try touch(home.appendingPathComponent("Recall/recall.db"))
    try touch(home.appendingPathComponent("Library/Application Support/Recall/recall.db"))

    #expect(RecallConfig.defaultDataDirectory(home: home).path == support(home))
}

@Test func theOldFolderCheckLooksForTheRealDatabaseName() {
    #expect(RecallConfig.legacyDatabaseFileName == RecallDatabase.fileName)
}
