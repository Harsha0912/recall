import Foundation
import RecallCore
import Testing

@testable import RecallStorage

let backupDay = Date(timeIntervalSince1970: 1_800_000_000)
let backupSettings = Data(#"{"excludedHosts": ["private.example"]}"#.utf8)

let plentyOfSpace: @Sendable (URL) -> Int64? = { _ in 1 << 40 }

enum BackupStop: Error { case now }

final class SharedKeys: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private let store = InMemoryKeyStore()

    func readKey(named name: KeyName) throws -> Data? {
        try lock.withLock { try store.readKey(named: name) }
    }

    func addKey(_ key: Data, named name: KeyName) throws -> Bool {
        try lock.withLock { try store.addKey(key, named: name) }
    }
}

actor Calls {
    private var left: Int

    init(_ left: Int) { self.left = left }

    func spend() throws {
        guard left > 0 else { throw BackupStop.now }
        left -= 1
    }
}

struct FailingStore: BackupStore {
    let inner: FolderBackupStore
    let calls: Calls

    func list() async throws -> [BackupFile] {
        try await calls.spend()
        return try await inner.list()
    }

    func put(_ file: URL, as name: String) async throws {
        try await calls.spend()
        try await inner.put(file, as: name)
    }

    func get(_ name: String, to destination: URL) async throws {
        try await calls.spend()
        try await inner.get(name, to: destination)
    }

    func delete(_ name: String) async throws {
        try await calls.spend()
        try await inner.delete(name)
    }
}

final class OldMac: @unchecked Sendable {
    let root: URL
    let folder: URL
    let keys = SharedKeys()
    let database: RecallDatabase
    let media: EncryptedFileStore
    let code = RecoveryCode()
    let locked: Data
    let store: FolderBackupStore

    init(moments: Int = 40) throws {
        root = try makeTemporaryFolder("backup")
        folder = root.appendingPathComponent("old", isDirectory: true)
        database = try RecallDatabase.open(in: folder, keyStore: keys)
        media = try EncryptedFileStore.open(in: folder, keyStore: keys)
        locked = try RecoveryKeys(from: keys).locked(with: code)
        store = FolderBackupStore(folder: root.appendingPathComponent("disk", isDirectory: true))
        try backupSettings.write(to: folder.appendingPathComponent("config.json"))
        for index in 0..<moments { try addMoment(index) }
        for index in 0..<4 {
            let start = backupDay.addingTimeInterval(Double(index) * 60)
            let sound = Data("sound \(index)".utf8)
            let audio = try media.write(
                sound,
                kind: .audio,
                startedAt: start,
                fileExtension: "m4a"
            )
            let saved = try database.audioSegments.insert(
                AudioSegment(
                    stream: .mic,
                    file: audio,
                    startedAt: start,
                    endedAt: start.addingTimeInterval(30),
                    bytes: sound.count
                )
            )
            _ = try database.transcripts.insert(
                TranscriptRecord(
                    audioSegmentID: saved.id,
                    stream: .mic,
                    startedAt: start,
                    endedAt: start.addingTimeInterval(30),
                    speaker: "Speaker \(index)",
                    text: "We agreed on the lighthouse plan number \(index)."
                )
            )
            let video = try media.write(
                Data("picture \(index)".utf8),
                kind: .video,
                startedAt: start,
                fileExtension: "mp4"
            )
            _ = try database.video.insertSegment(
                VideoSegment(
                    displayID: 1,
                    file: video,
                    startedAt: start,
                    endedAt: start.addingTimeInterval(60),
                    bytes: 9,
                    width: 100,
                    height: 100
                )
            )
        }
        _ = try database.pins.insert(Pin(time: backupDay, app: "Notes", title: "Keep this"))
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func forgetEveryBackup() throws {
        try database.database.execute("DELETE FROM backup_started")
    }

    func addMoment(_ index: Int) throws {
        try database.moments.insert(
            Moment(
                timestamp: backupDay.addingTimeInterval(Double(index)),
                appName: "Notes",
                bundleID: "com.example.notes",
                windowTitle: "Window \(index)",
                text: "Harbor note \(index) " + String(repeating: "tide \(index) ", count: 200),
                source: .accessibility
            )
        )
    }

    func backup(to other: (any BackupStore)? = nil, partBytes: Int = 100_000) throws
        -> HistoryBackup
    {
        var backup = HistoryBackup(
            database: database,
            dataDirectory: folder,
            keys: try RecoveryKeys(from: keys),
            lockedKeys: locked,
            store: other ?? store,
            partBytes: partBytes
        )
        backup.freeBytes = plentyOfSpace
        return backup
    }

    func backup(
        from database: RecallDatabase,
        in folder: URL,
        to other: (any BackupStore)? = nil
    ) throws -> HistoryBackup {
        var backup = HistoryBackup(
            database: database,
            dataDirectory: folder,
            keys: try RecoveryKeys(from: keys),
            lockedKeys: locked,
            store: other ?? store,
            partBytes: 100_000
        )
        backup.freeBytes = plentyOfSpace
        return backup
    }

    func keepSafetyCopy(key: Data, placed: () throws -> Void) throws {
        let staging = try BackupStaging(in: folder)
        defer { staging.finish() }
        try database.keepSafetyCopy(
            key: key,
            now: backupDay,
            preparedAt: staging.url("safety-copy"),
            freeBytes: plentyOfSpace,
            reached: { if $0 == .copyPlaced { try placed() } }
        )
    }

    func names() throws -> BackupNames {
        BackupNames(
            owner: try RecoveryKeys(from: keys).fingerprint,
            line: try database.backupLine().id
        )
    }

    func newMac(_ name: String = "new", keys: SharedKeys = SharedKeys()) -> NewMac {
        NewMac(folder: root.appendingPathComponent(name, isDirectory: true), keys: keys)
    }

    func files() async throws -> [String] {
        try await store.list().map(\.name).sorted()
    }

    func damage(_ name: String, _ change: (inout Data) -> Void) throws {
        let url = store.folder.appendingPathComponent(name)
        var data = try Data(contentsOf: url)
        change(&data)
        try data.write(to: url)
    }
}

struct NewMac {
    let folder: URL
    let keys: SharedKeys

    func restore(from store: any BackupStore) -> HistoryRestore {
        HistoryRestore(store: store, dataDirectory: folder, keyStore: keys)
    }

    func open() throws -> RecallDatabase {
        try #require(try RecallDatabase.openExisting(in: folder, keyStore: keys))
    }

    var isUntouched: Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let hasKeys = [KeyName.database, .media].contains {
            (try? keys.readKey(named: $0)) != nil
        }
        return !hasKeys && names.allSatisfy { $0.hasSuffix(".lock") }
    }
}

func expectSame(_ new: RecallDatabase, as old: RecallDatabase) throws {
    #expect(try new.schemaVersion() == old.schemaVersion())
    #expect(try new.moments.count() == old.moments.count())
    #expect(
        try new.moments.search("harbor").map(\.moment)
            == old.moments.search("harbor").map(\.moment)
    )
    #expect(
        try new.transcripts.search("lighthouse").map(\.record)
            == old.transcripts.search("lighthouse").map(\.record)
    )
    let all = (Date.distantPast, Date.distantFuture)
    #expect(
        try new.audioSegments.segments(from: all.0, to: all.1)
            == old.audioSegments.segments(from: all.0, to: all.1)
    )
    #expect(
        try new.video.segments(from: all.0, to: all.1)
            == old.video.segments(from: all.0, to: all.1)
    )
    #expect(try new.pins.newest() == old.pins.newest())
    for table in [
        "moments", "moment_blocks", "text_blocks", "pins", "transcript_segments",
        "audio_segments", "video_segments", "frames", "away",
    ] {
        let (left, right) = (try rows(of: table, in: new), try rows(of: table, in: old))
        #expect(left == right, "\(table)")
    }
}

private func rows(of table: String, in database: RecallDatabase) throws -> [String] {
    let info = try database.database.prepare("SELECT name FROM pragma_table_info('\(table)')")
    var columns: [String] = []
    while try info.step() { columns.append("quote(\(info.string(at: 0) ?? ""))") }
    #expect(!columns.isEmpty, "\(table)")
    let all = try database.database.prepare(
        "SELECT \(columns.joined(separator: " || ',' || ")) FROM \(table) ORDER BY 1"
    )
    var rows: [String] = []
    while try all.step() { rows.append(all.string(at: 0) ?? "") }
    return rows
}

actor HookedStore: BackupStore {
    let inner: FolderBackupStore
    private let trigger: String
    private var hook: (@Sendable () throws -> Void)?

    init(
        inner: FolderBackupStore,
        onceAfter trigger: String,
        _ hook: @escaping @Sendable () throws -> Void
    ) {
        self.inner = inner
        self.trigger = trigger
        self.hook = hook
    }

    func list() async throws -> [BackupFile] { try await inner.list() }

    func put(_ file: URL, as name: String) async throws {
        try await inner.put(file, as: name)
        guard name.contains(trigger), let hook else { return }
        self.hook = nil
        try hook()
    }

    func get(_ name: String, to destination: URL) async throws {
        try await inner.get(name, to: destination)
    }

    func delete(_ name: String) async throws { try await inner.delete(name) }
}
