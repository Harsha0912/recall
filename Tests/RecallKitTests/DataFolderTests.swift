import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

private func permissions(_ path: String) throws -> Int? {
    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    return (attributes[.posixPermissions] as? NSNumber)?.intValue
}

private func newFolderURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-folder-tests-\(UUID().uuidString)")
}

@Test func databaseAndSideFilesAreReadableByTheOwnerOnly() throws {
    let folder = newFolderURL()
    let store = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()).moments
    try store.insert(makeMoment("private"))

    let databasePath = folder.appendingPathComponent(RecallDatabase.fileName).path
    #expect(try permissions(folder.path) == 0o700)
    for suffix in ["", "-wal", "-shm"] {
        #expect(try permissions(databasePath + suffix) == 0o600, "\(suffix)")
    }
}

@Test func openTightensAnExistingFolderAndDatabase() throws {
    let folder = newFolderURL()
    let keyStore = InMemoryKeyStore()
    do {
        let store = try RecallDatabase.open(in: folder, keyStore: keyStore).moments
        try store.insert(makeMoment("private"))
    }
    let databasePath = folder.appendingPathComponent(RecallDatabase.fileName).path
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: databasePath)

    _ = try RecallDatabase.open(in: folder, keyStore: keyStore).moments

    #expect(try permissions(folder.path) == 0o700)
    #expect(try permissions(databasePath) == 0o600)
}

@Test func openExistingCreatesNothingWhenThereIsNoDatabase() throws {
    let folder = newFolderURL()
    let keyStore = InMemoryKeyStore()

    #expect(try RecallDatabase.openExisting(in: folder, keyStore: keyStore) == nil)

    #expect(!FileManager.default.fileExists(atPath: folder.path))
    #expect(try keyStore.readKey() == nil)
}

private func makeMoment(_ text: String) -> Moment {
    Moment(
        timestamp: Date(timeIntervalSince1970: 1_000),
        appName: "Notes",
        bundleID: "com.apple.Notes",
        windowTitle: "",
        text: text,
        source: .accessibility
    )
}
