import Foundation
import RecallCore
import RecallScreen
import RecallTestSupport
import Testing

@testable import RecallKit
@testable import RecallStorage

final class ScriptedScreen: ScreenSnapshotProvider {
    var current: ScreenSnapshot?
    var time = DeleteRig.now
    var isRecallInFront = false
    var whileReading = {}

    func snapshot() -> ScreenSnapshot? {
        whileReading()
        return current
    }
}

final class DeleteRig {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let readEvery: TimeInterval = 10

    struct Deleter {
        let rig: DeleteRig

        @discardableResult
        func deleteLast(minutes: Int, now: Date) throws -> DeletionReport {
            try rig.keepReading(until: now)
            return try rig.appDeleter.deleteLast(minutes: minutes, now: now)
        }
    }

    let folder = temporaryFolder()
    private let elsewhere = temporaryFolder("recall-restore")
    private let code = RecoveryCode()
    let keys = InMemoryKeyStore()
    let screen = ScriptedScreen()
    private(set) var database: RecallDatabase
    private(set) var pipeline: CapturePipeline
    var isReading = true
    private let shortestUpdateGap: TimeInterval

    init(shortestUpdateGap: TimeInterval = 0) throws {
        self.shortestUpdateGap = shortestUpdateGap
        database = try RecallDatabase.open(in: folder, keyStore: keys)
        pipeline = Self.pipeline(screen, database, shortestUpdateGap)
    }

    private static func pipeline(
        _ screen: ScriptedScreen,
        _ database: RecallDatabase,
        _ gap: TimeInterval
    ) -> CapturePipeline {
        CapturePipeline(
            provider: screen,
            store: database.moments,
            exclusions: ExclusionList(
                bundleIDs: ["test.Vault"],
                hosts: [],
                privateWindowMarkers: []
            ),
            shortestUpdateGap: gap,
            clock: { screen.current?.capturedAt ?? screen.time }
        )
    }

    var appDeleter: RecentDeleter {
        RecentDeleter(database: database, mediaFolder: MediaFolder(dataDirectory: folder))
    }

    var deleter: Deleter { Deleter(rig: self) }

    func keepReading(until end: Date) throws {
        guard isReading, var snapshot = screen.current else { return }
        var time = snapshot.capturedAt + Self.readEvery
        while time < end {
            snapshot.capturedAt = time
            screen.current = snapshot
            _ = try pipeline.captureOnce()
            time += Self.readEvery
        }
    }

    @discardableResult
    func show(
        _ text: String,
        title: String = "Diary",
        app: String = "Notes",
        url: String? = nil,
        newestPart: Bool = false,
        at offset: TimeInterval
    ) throws
        -> CaptureOutcome
    {
        try keepReading(until: Self.now + offset)
        isReading = true
        screen.current = ScreenSnapshot(
            appName: app,
            bundleID: "test.\(app)",
            windowTitle: title,
            url: url,
            text: text,
            capturedAt: Self.now + offset
        )
        screen.current?.isNewestPart = newestPart
        return try pipeline.captureOnce()
    }

    func leave(_ text: String, title: String = "Diary", from first: Int, through last: Int) throws {
        for offset in stride(from: first, through: last, by: 10) {
            try show(text, title: title, at: Double(offset))
        }
    }

    func pause(at offset: TimeInterval) throws {
        try keepReading(until: Self.now + offset)
        screen.current?.capturedAt = Self.now + offset
        pipeline.stopLooking()
        isReading = false
    }

    func readNothing(from first: Double, through last: Double) throws {
        try keepReading(until: Self.now + first)
        screen.current = nil
        for offset in stride(from: first, through: last, by: Self.readEvery) {
            screen.time = Self.now + offset
            #expect(try pipeline.captureOnce() == .nothingOnScreen)
        }
    }

    func restart(at offset: TimeInterval) throws {
        try pause(at: offset)
        database = try secondConnection()
        pipeline = Self.pipeline(screen, database, shortestUpdateGap)
    }

    func secondConnection() throws -> RecallDatabase {
        try RecallDatabase(
            databaseURL: folder.appendingPathComponent(RecallDatabase.fileName),
            keyStore: keys
        )
    }

    @discardableResult
    func deleteFromTheCommand(minutes: Int = 15, now: Date = now) throws -> DeletionReport {
        try RecentDeleter(
            database: try secondConnection(),
            mediaFolder: MediaFolder(dataDirectory: folder)
        ).deleteLast(minutes: minutes, now: now)
    }

    func expectOnlyTheOpenPageGoes(sourceLocation: SourceLocation = #_sourceLocation) throws {
        let before = try texts()
        let report = try deleter.deleteLast(minutes: 15, now: Self.now)
        #expect(report.records.moments == 1, sourceLocation: sourceLocation)
        #expect(try texts() == before.dropLast(), sourceLocation: sourceLocation)
    }

    func texts() throws -> [String] {
        try database.moments.moments(from: .distantPast, to: .distantFuture).map(\.text)
    }

    private var store: FolderBackupStore {
        FolderBackupStore(folder: elsewhere.appendingPathComponent("disk", isDirectory: true))
    }

    private func backup() throws -> HistoryBackup {
        _ = try keys.loadOrCreateKey(named: .media)
        let recovery = try RecoveryKeys(from: keys)
        return HistoryBackup(
            database: database,
            dataDirectory: folder,
            keys: recovery,
            lockedKeys: try recovery.locked(with: code),
            store: store
        )
    }

    func backUp(at offset: TimeInterval) async throws {
        let receipt = try await backup().run(now: Self.now + offset)
        #expect(receipt.leftovers.isEmpty)
    }

    func restored() async throws -> (result: RestoredHistory, database: RecallDatabase) {
        try await backup().sendDeletions()
        let new = elsewhere.appendingPathComponent("new", isDirectory: true)
        let newKeys = NewMacKeys()
        let restore = HistoryRestore(store: store, dataDirectory: new, keyStore: newKeys)
        let result = try await restore.run(code: code)
        let restored = try RecallDatabase.openExisting(in: new, keyStore: newKeys)
        return (result, try #require(restored))
    }

    func expectSameHistory(in new: RecallDatabase) throws {
        for table in [
            "moments", "moment_blocks", "text_blocks", "pins", "video_segments", "frames",
        ] {
            let (left, right) = (try rows(of: table, in: new), try rows(of: table, in: database))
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

    func cleanUp() {
        for url in [folder, elsewhere] { try? FileManager.default.removeItem(at: url) }
    }
}

private final class NewMacKeys: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private let store = InMemoryKeyStore()

    func readKey(named name: KeyName) throws -> Data? {
        try lock.withLock { try store.readKey(named: name) }
    }

    func addKey(_ key: Data, named name: KeyName) throws -> Bool {
        try lock.withLock { try store.addKey(key, named: name) }
    }
}
