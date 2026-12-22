import Foundation
import Testing

@testable import RecallStorage

private func mark(_ database: Database) throws {
    try database.execute("PRAGMA application_id = 680")
}

private func isMarked(_ database: Database) throws -> Bool {
    let statement = try database.prepare("PRAGMA application_id")
    return try statement.step() && statement.int(at: 0) == 680
}

@Test(arguments: [false, true], [RecallDatabase.OpenStep.measured, .opened])
func aDatabaseSwappedWhileItOpensIsNeverTakenForTheNewOne(
    isNew: Bool,
    step: RecallDatabase.OpenStep
) throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent("recall-swap-\(UUID().uuidString)")
    defer { try? files.removeItem(at: root) }
    let keys = InMemoryKeyStore()
    let other = root.appendingPathComponent("other")
    try mark(RecallDatabase.open(in: other, keyStore: keys).database)
    let folder = root.appendingPathComponent("history")
    if isNew {
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
    } else {
        _ = try RecallDatabase.open(in: folder, keyStore: keys)
    }
    let url = folder.appendingPathComponent(RecallDatabase.fileName)
    let replacement = HistoryFileID(path: other.appendingPathComponent(url.lastPathComponent).path)
    var swapped = false
    let (database, identity) = try RecallDatabase.connect(
        databaseURL: url,
        keyStore: keys,
        during: { now in
            guard now == step, !swapped else { return }
            swapped = true
            try files.moveItem(at: folder, to: root.appendingPathComponent("aside"))
            try files.moveItem(at: other, to: folder)
        }
    )
    #expect(swapped)
    #expect(identity == replacement)
    #expect(try isMarked(database))
    #expect(try Schema.version(of: database) == Schema.latestVersion)
}

@Test func aNewDatabaseFileIsKnownFromTheStart() throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appendingPathComponent("recall-new-\(UUID().uuidString)")
    defer { try? files.removeItem(at: folder) }
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    let database = try RecallDatabase(
        databaseURL: folder.appendingPathComponent(RecallDatabase.fileName),
        keyStore: InMemoryKeyStore()
    )
    #expect(database.isInPlace)
}

@Test func anOlderDatabaseSwappedInWhileOpeningStillGetsItsUpgradeBackup() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent("recall-old-\(UUID().uuidString)")
    defer { try? files.removeItem(at: root) }
    let keys = InMemoryKeyStore()
    let key = try keys.loadOrCreateKey(named: .database)
    let other = root.appendingPathComponent("other")
    let folder = root.appendingPathComponent("history")
    for directory in [other, folder] {
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    let url = folder.appendingPathComponent(RecallDatabase.fileName)
    do {
        let old = try Database(url: other.appendingPathComponent(url.lastPathComponent), key: key)
        try Schema.migrate(old, steps: Array(Schema.migrations.dropLast()))
    }
    var swapped = false
    let (database, identity) = try RecallDatabase.connect(
        databaseURL: url,
        keyStore: keys,
        during: { step in
            guard step == .measured, !swapped else { return }
            swapped = true
            try files.moveItem(at: folder, to: root.appendingPathComponent("aside"))
            try files.moveItem(at: other, to: folder)
        }
    )
    #expect(identity == HistoryFileID(path: url.path))
    #expect(try Schema.version(of: database) == Schema.latestVersion)
    let names = try files.contentsOfDirectory(atPath: folder.path)
    #expect(names.contains { $0.contains("-backup-") })
}

@Test(
    arguments: [false, true],
    [RecallDatabase.OpenStep.measured, .opened]
)
func aHistoryThatLeavesWhileItOpensIsNotBroughtBack(
    moved: Bool,
    step: RecallDatabase.OpenStep
) throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent("recall-left-\(UUID().uuidString)")
    defer { try? files.removeItem(at: root) }
    let keys = InMemoryKeyStore()
    let folder = root.appendingPathComponent("history")
    _ = try RecallDatabase.open(in: folder, keyStore: keys)
    #expect(throws: (any Error).self) {
        try RecallDatabase.connect(
            databaseURL: folder.appendingPathComponent(RecallDatabase.fileName),
            keyStore: keys,
            during: { now in
                guard now == step else { return }
                if moved {
                    try files.moveItem(at: folder, to: root.appendingPathComponent("aside"))
                } else {
                    try files.removeItem(at: folder)
                }
            }
        )
    }
    #expect(!files.fileExists(atPath: folder.path))
}

@Test func aFileThatKeepsChangingIsNeverTrusted() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent("recall-flip-\(UUID().uuidString)")
    defer { try? files.removeItem(at: root) }
    let keys = InMemoryKeyStore()
    let folder = root.appendingPathComponent("history")
    let other = root.appendingPathComponent("other")
    let spare = root.appendingPathComponent("spare")
    for directory in [folder, other] {
        _ = try RecallDatabase.open(in: directory, keyStore: keys)
    }
    var opens = 0
    let (_, identity) = try RecallDatabase.connect(
        databaseURL: folder.appendingPathComponent(RecallDatabase.fileName),
        keyStore: keys,
        during: { step in
            guard step == .opened else { return }
            opens += 1
            try files.moveItem(at: folder, to: spare)
            try files.moveItem(at: other, to: folder)
            try files.moveItem(at: spare, to: other)
        }
    )
    #expect(opens == RecallDatabase.openAttempts)
    #expect(identity == nil)
}

@Test(arguments: [false, true], [RecallDatabase.OpenStep.measured, .opened])
func aHistoryEmptiedWhileItOpensIsNotStartedAnew(
    replaced: Bool,
    step: RecallDatabase.OpenStep
) throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory
        .appendingPathComponent("recall-empty-\(UUID().uuidString)")
    defer { try? files.removeItem(at: folder) }
    let keys = InMemoryKeyStore()
    _ = try RecallDatabase.open(in: folder, keyStore: keys)
    let url = folder.appendingPathComponent(RecallDatabase.fileName)
    var emptied = false
    #expect(throws: (any Error).self) {
        try RecallDatabase.connect(
            databaseURL: url,
            keyStore: keys,
            during: { now in
                guard now == step, !emptied else { return }
                emptied = true
                if replaced {
                    try files.moveItem(at: url, to: folder.appendingPathComponent("aside"))
                    try Data().write(to: url)
                } else {
                    try FileHandle(forWritingTo: url).truncate(atOffset: 0)
                }
            }
        )
    }
    #expect(emptied)
    #expect(try files.attributesOfItem(atPath: url.path)[.size] as? Int == 0)
}

@Test(arguments: [false, true])
func onlyAnAutomaticTryStopsWhenTheHistoryIsSwapped(isAutomatic: Bool) throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent("recall-auto-\(UUID().uuidString)")
    defer { try? files.removeItem(at: root) }
    let keys = InMemoryKeyStore()
    let folder = root.appendingPathComponent("history")
    let other = root.appendingPathComponent("other")
    try mark(RecallDatabase.open(in: other, keyStore: keys).database)
    _ = try RecallDatabase.open(in: folder, keyStore: keys)
    let url = folder.appendingPathComponent(RecallDatabase.fileName)
    var swapped = false
    func open() throws -> Database {
        try RecallDatabase.connect(
            databaseURL: url,
            keyStore: keys,
            creates: false,
            needsHistory: true,
            isAutomatic: isAutomatic,
            during: { step in
                guard step == .opened, !swapped else { return }
                swapped = true
                try files.moveItem(at: folder, to: root.appendingPathComponent("aside"))
                try files.moveItem(at: other, to: folder)
            }
        ).0
    }
    if isAutomatic {
        #expect(throws: StorageError.historyMissing(path: url.path)) { try open() }
    } else {
        #expect(try isMarked(open()))
    }
    #expect(swapped)
}
