import Foundation
import RecallCore
import RecallTestSupport
import Testing

@testable import RecallAudio
@testable import RecallDrive
@testable import RecallKit
@testable import RecallStorage

private let now = DeleteRig.now
private let day: TimeInterval = 24 * 60 * 60

private func ago(minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
private func ago(days: Double) -> Date { now.addingTimeInterval(-days * day) }

private let openWord = "glimberfast"
private let keptWord = "harborkept"
private let scenes: [(minutes: Double, word: String)] = [
    (4_320, keptWord), (1_200, "dorvexplin"), (50, "mulkrantho"), (12, "vexilbrand"),
    (2, "quokkazorp"),
]

private final class LockedKeys: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private let store = InMemoryKeyStore()

    func readKey(named name: KeyName) throws -> Data? {
        try lock.withLock { try store.readKey(named: name) }
    }

    func addKey(_ key: Data, named name: KeyName) throws -> Bool {
        try lock.withLock { try store.addKey(key, named: name) }
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private let work: () throws -> Void
    private var result: Result<Void, any Error>?

    init(_ work: @escaping () throws -> Void) { self.work = work }

    func run() {
        lock.withLock {
            if result == nil { result = Result(catching: work) }
        }
    }

    func check() throws { try #require(lock.withLock { result }).get() }
}

private final class DriveMac: @unchecked Sendable {
    let folder: URL
    let keyStore: any KeyStore
    let database: RecallDatabase
    let media: EncryptedFileStore
    let drive: FakeGoogleDrive
    let code: RecoveryCode
    private let openPage = Moment(
        timestamp: ago(minutes: 90),
        appName: "Editor",
        bundleID: "com.example.editor",
        windowTitle: "\(openWord) page",
        url: "https://\(openWord).example/page",
        text: "\(openWord) was left open",
        source: .accessibility,
        updatedAt: ago(minutes: 80)
    )

    init(
        folder: URL,
        keyStore: any KeyStore,
        database: RecallDatabase,
        drive: FakeGoogleDrive = FakeGoogleDrive(),
        code: RecoveryCode = RecoveryCode()
    ) throws {
        self.folder = folder
        self.keyStore = keyStore
        self.database = database
        self.drive = drive
        self.code = code
        media = try EncryptedFileStore.open(in: folder, keyStore: keyStore)
    }

    convenience init() throws {
        let folder = temporaryFolder("recall-every-delete")
        let keys = LockedKeys()
        let database = try RecallDatabase.open(in: folder, keyStore: keys)
        try self.init(folder: folder, keyStore: keys, database: database)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    var recordings: MediaFolder { MediaFolder(dataDirectory: folder) }
    var deleter: RecentDeleter { RecentDeleter(database: database, mediaFolder: recordings) }

    func files() throws -> Set<String> { try database.mediaFilePaths() }

    func addPage(_ word: String, at time: Date) throws {
        try database.moments.insert(
            Moment(
                timestamp: time,
                appName: "Notes",
                bundleID: "com.example.notes",
                windowTitle: "\(word) title",
                url: "https://\(word).example/page",
                text: "\(word) was on the screen",
                source: .accessibility
            )
        )
        try database.pins.insert(
            Pin(
                time: time.addingTimeInterval(1),
                app: "Notes",
                title: "\(word) title",
                note: "\(word) pinned"
            )
        )
    }

    @discardableResult
    func addSound(_ word: String, at time: Date) throws -> AudioSegment {
        let sound = Data("sound of \(word)".utf8)
        let file = try media.write(sound, kind: .audio, startedAt: time, fileExtension: "m4a")
        return try database.audioSegments.insert(
            AudioSegment(
                stream: .mic,
                file: file,
                startedAt: time,
                endedAt: time.addingTimeInterval(20),
                bytes: sound.count
            )
        )
    }

    func addWords(_ word: String, at time: Date, from sound: AudioSegment? = nil) throws {
        try database.transcripts.insert(
            TranscriptRecord(
                audioSegmentID: sound?.id,
                stream: .mic,
                startedAt: time,
                endedAt: time.addingTimeInterval(20),
                speaker: "\(word) speaker",
                text: "\(word) was said aloud"
            )
        )
    }

    func addVideo(at time: Date, showing copies: [UUID] = [], bytes: Int = 64) throws {
        let file = try media.write(
            Data(repeating: 7, count: bytes),
            kind: .video,
            startedAt: time,
            fileExtension: "mp4"
        )
        _ = try database.insertVideo(
            VideoSegment(
                displayID: 1,
                file: file,
                startedAt: time,
                endedAt: time.addingTimeInterval(5),
                bytes: bytes,
                width: 2,
                height: 2
            ),
            frames: [
                PendingFrame(capturedAt: time.addingTimeInterval(1), offsetMilliseconds: 1_000)
            ],
            showing: copies
        )
    }

    func addRecallWindow(_ word: String, at time: Date) throws {
        let copy = Moment(
            timestamp: time,
            appName: OwnApp.name,
            bundleID: OwnApp.bundleID,
            windowTitle: "\(word) results",
            text: "\(word) was found in Recall",
            source: .accessibility
        )
        try database.moments.insert(copy)
        try addVideo(at: time, showing: [copy.id])
    }

    func fill() throws {
        for scene in scenes {
            if scene.minutes == 50 {
                try database.moments.insert(openPage)
                try database.pins.insert(
                    Pin(
                        time: ago(minutes: 89),
                        app: openPage.appName,
                        title: openPage.windowTitle,
                        url: openPage.url,
                        note: "\(openWord) pinned"
                    )
                )
            }
            let time = ago(minutes: scene.minutes)
            try addPage(scene.word, at: time)
            try addWords(scene.word, at: time, from: addSound(scene.word, at: time))
            try addVideo(at: time)
            try addRecallWindow(scene.word, at: time.addingTimeInterval(30))
        }
        try addVectors()
    }

    private func addVectors() throws {
        let model = "generated"
        let pages = try database.embeddings.pendingMoments(
            model: model,
            settledBefore: .distantFuture,
            limit: 100
        )
        for page in pages {
            let vector = [Float](repeating: Float(page.rowID), count: 8)
            #expect(try database.embeddings.save([vector], for: page, model: model))
        }
        let speech = try database.embeddings.pendingTranscripts(
            model: model,
            settledBefore: .distantFuture,
            limit: 100
        )
        for words in speech {
            let vector = [Float](repeating: 0.5, count: 8)
            #expect(try database.embeddings.save([vector], for: words, model: model))
        }
        #expect(pages.count == 2 * scenes.count + 1 && speech.count == scenes.count)
    }

    func changeTheOpenPage() throws {
        var changed = openPage
        changed.text += "\nand \(openWord) grew later"
        changed.updatedAt = ago(minutes: 1)
        #expect(try database.moments.update(changed, replacing: openPage))
    }

    func choose(settings: String) throws {
        try Data(settings.utf8).write(to: ConfigFile.url(in: folder), options: .atomic)
    }

    func fullBackup() throws -> FullBackup {
        let drive = drive
        var backup = FullBackup(
            database: database,
            dataDirectory: folder,
            keys: try RecoveryKeys(from: keyStore),
            connect: { drive.client }
        )
        backup.sleep = { _ in }
        return backup
    }

    func turnOnBackup() async throws { try await fullBackup().turnOn(code: code, now: now) }

    func backUpRecordings() async throws {
        let report = try await fullBackup().copyRecordings(finishedBefore: ago(days: -30))
        #expect(report.problem == nil)
    }

    func backUp(at time: Date = now) async throws {
        _ = try await fullBackup().run(now: time)
        try await backUpRecordings()
    }

    func sendDeletions() async throws {
        try await fullBackup().sendDeletions()
        try await backUpRecordings()
    }

    func onDrive() throws -> Set<String> {
        let line = try #require(try database.currentBackupLine()).id
        return Set(
            drive.names().compactMap(RecordingName.init).filter { $0.line == line }.map(\.file)
        )
    }

    @discardableResult
    func cleanUp(at time: Date, policy chosen: RetentionPolicy? = nil) throws -> RetentionReport {
        let config = try ConfigFile.load(dataDirectory: folder)
        let policy = chosen ?? RetentionPolicy.resolve(config: config, hardware: .light)
        return try RetentionJob(database: database, mediaFolder: recordings, policy: policy)
            .run(now: time)
    }

    func restore() async throws -> DriveMac {
        let folder = temporaryFolder("recall-every-restore")
        let keys = LockedKeys()
        let drive = drive
        var restore = FullRestore(
            dataDirectory: folder,
            keyStore: keys,
            connect: { drive.client }
        )
        restore.sleep = { _ in }
        _ = try await restore.run(code: code)
        let database = try #require(
            try RecallDatabase.openExisting(in: folder, keyStore: keys)
        )
        return try DriveMac(
            folder: folder,
            keyStore: keys,
            database: database,
            drive: drive,
            code: code
        )
    }

    func leaveTheOldMacBehind() async throws {
        try await turnOnBackup()
        try await backUp()
        do {
            try await fullBackup().removeOldMacsBackup()
        } catch FullBackupError.oldMacHoldsMore(let extras) {
            try await fullBackup().removeOldMacsBackup(agreedTo: extras)
        }
    }

    func expectCannotPlay(_ file: String) async throws {
        #expect(try !files().contains(file))
        #expect(!drive.names().contains { $0.hasSuffix(file) })
        let player = try #require(try fullBackup().player())
        await #expect(throws: RestoreError.notOnDrive(file)) {
            _ = try await player.restore(file)
        }
    }

    func expectHolds(
        _ kept: [String],
        without gone: [String],
        files goneFiles: Set<String>,
        sameAs old: DriveMac
    ) async throws {
        for table in Self.tables {
            let (here, there) = (try rows(of: table), try old.rows(of: table))
            #expect(here == there, "\(table)")
        }
        for word in gone {
            #expect(try database.moments.search(word).isEmpty, "\(word)")
            #expect(try database.moments.search(word, app: OwnApp.bundleID).isEmpty, "\(word)")
            #expect(try database.transcripts.search(word).isEmpty, "\(word)")
            #expect(try indexedTerms(like: word) == 0, "\(word)")
        }
        for word in kept {
            #expect(try !database.moments.search(word).isEmpty, "\(word)")
            #expect(try indexedTerms(like: word) > 0, "\(word)")
        }
        let key = try #require(try keyStore.readKey(named: .database))
        let pages = try RawPages(key: key).counts(
            of: gone + kept,
            in: folder.appendingPathComponent(RecallDatabase.fileName)
        )
        for word in gone { #expect(pages[word] == 0, "\(word)") }
        for word in kept { #expect((pages[word] ?? 0) > 0, "\(word)") }
        for file in goneFiles { try await expectCannotPlay(file) }
        let player = try #require(try fullBackup().player())
        for file in try files() {
            _ = try await player.restore(file)
            #expect(try !media.read(file).isEmpty)
        }
        #expect(!database.hasPendingPurge)
    }

    private static let tables = [
        "moments", "moment_blocks", "text_blocks", "pins", "transcript_segments",
        "audio_segments", "video_segments", "frames", "away", "moment_embeddings",
        "transcript_embeddings", "embedding_vectors",
    ]

    private func rows(of table: String) throws -> [String] {
        let info = try database.database.prepare("SELECT name FROM pragma_table_info('\(table)')")
        var columns: [String] = []
        while try info.step() { columns.append("quote(\(info.string(at: 0) ?? ""))") }
        try #require(!columns.isEmpty, "\(table)")
        let all = try database.database.prepare(
            "SELECT \(columns.joined(separator: " || ',' || ")) FROM \(table) ORDER BY 1"
        )
        var rows: [String] = []
        while try all.step() { rows.append(all.string(at: 0) ?? "") }
        return rows
    }

    private func indexedTerms(like word: String) throws -> Int {
        var found = 0
        for index in Schema.searchIndexes {
            try database.database.execute(
                "CREATE VIRTUAL TABLE temp.\(index)_seen USING fts5vocab(main, \(index), row)"
            )
            do {
                let terms = try database.database.prepare(
                    "SELECT count(*) FROM temp.\(index)_seen WHERE term LIKE ?"
                )
                try terms.bind("\(word)%", at: 1)
                if try terms.step() { found += terms.int(at: 0) }
            }
            try database.database.execute("DROP TABLE temp.\(index)_seen")
        }
        return found
    }
}

private enum PersonDelete: Sendable, CustomTestStringConvertible {
    case menu(minutes: Int)
    case command(minutes: Int)
    case tryAgain(minutes: Int)

    static let all: [PersonDelete] = [
        .menu(minutes: 5), .menu(minutes: 15), .menu(minutes: 60), .menu(minutes: 1_440),
        .command(minutes: 60), .command(minutes: RecentDuration.maximumMinutes),
        .tryAgain(minutes: 60),
    ]

    var testDescription: String {
        switch self {
        case .menu(let minutes): "Delete Recent, \(minutes) minutes"
        case .command(let minutes): "recall delete, \(minutes) minutes"
        case .tryAgain(let minutes): "Try Again, \(minutes) minutes"
        }
    }

    private var minutes: Int {
        switch self {
        case .menu(let minutes), .command(let minutes), .tryAgain(let minutes): minutes
        }
    }

    var goneWords: [String] {
        scenes.filter { $0.minutes <= Double(minutes) }.map(\.word) + [openWord]
    }

    var keptWords: [String] {
        scenes.filter { $0.minutes > Double(minutes) }.map(\.word)
    }

    func delete(on mac: DriveMac) throws {
        let report: DeletionReport
        switch self {
        case .menu(let minutes):
            report = try mac.deleter.delete(DeletionPeriod(minutes: minutes, now: now))
        case .command(let minutes):
            let database = try #require(
                try RecallDatabase.openExisting(
                    in: mac.folder,
                    keyStore: mac.keyStore,
                    needsHistory: true
                )
            )
            report = try RecentDeleter(database: database, mediaFolder: mac.recordings)
                .deleteLast(minutes: minutes, now: now)
        case .tryAgain(let minutes):
            let chosen = ContinuousClock.now
            let period = DeletionPeriod(minutes: minutes, now: now, instant: chosen)
            let waiting = try mac.database.hasDeletionsWaitingForBackup()
            try mac.database.database.execute(
                "CREATE TEMP TRIGGER refuse BEFORE DELETE ON audio_segments "
                    + "BEGIN SELECT RAISE(ABORT, 'refused'); END"
            )
            #expect(throws: (any Error).self) { try mac.deleter.delete(period) }
            try mac.database.database.execute("DROP TRIGGER refuse")
            #expect(try mac.database.hasDeletionsWaitingForBackup() == waiting)
            report = try mac.deleter.retry(period, now: now, instant: chosen)
        }
        #expect(report.records.purged)
        #expect(report.fileErrors.isEmpty)
        #expect(DatabaseUpgrade.backups(in: mac.folder).isEmpty)
    }
}

private enum DeleteTime: CaseIterable, Sendable {
    case beforeTheFirstBackup, duringTheFirstBackup, duringALaterBackup, whileDriveIsAway
    case twiceInARow
}

private func deleteDuringABackup(_ way: PersonDelete, on mac: DriveMac, at time: Date) async throws
{
    let deletion = Once { try way.delete(on: mac) }
    mac.drive.onRequest { _, what in
        if what.hasPrefix("PUT") { deletion.run() }
        return nil
    }
    defer { mac.drive.onRequest { _, _ in nil } }
    await #expect(throws: HistoryBackupError.deletedMeanwhile) {
        _ = try await mac.fullBackup().run(now: time)
    }
    #expect(try mac.fullBackup().isDue(now: time))
    try deletion.check()
}

@Suite struct EveryDeleteThenRestoreTests {
    @Test(arguments: PersonDelete.all)
    fileprivate func whatAPersonDeletesStaysGone(way: PersonDelete) async throws {
        let mac = try DriveMac()
        try mac.fill()
        try await mac.turnOnBackup()
        try await mac.backUp()
        try mac.changeTheOpenPage()
        let before = try mac.files()
        #expect(try mac.onDrive() == before)

        try way.delete(on: mac)
        #expect(try mac.database.hasDeletionsWaitingForBackup())
        try await mac.sendDeletions()

        let gone = try before.subtracting(mac.files())
        #expect(!gone.isEmpty)
        let new = try await mac.restore()
        try await new.expectHolds(way.keptWords, without: way.goneWords, files: gone, sameAs: mac)
    }

    @Test(
        arguments: DeleteTime.allCases,
        [PersonDelete.menu(minutes: 15), .tryAgain(minutes: 60)]
    )
    fileprivate func itStaysGoneWheneverItWasDeleted(time: DeleteTime, way: PersonDelete)
        async throws
    {
        let mac = try DriveMac()
        try mac.fill()
        let before = try mac.files()
        try await mac.turnOnBackup()
        let later = now.addingTimeInterval(60)
        switch time {
        case .beforeTheFirstBackup:
            try mac.changeTheOpenPage()
            try way.delete(on: mac)
            #expect(try !mac.database.hasDeletionsWaitingForBackup())
            try await mac.backUp()
        case .duringTheFirstBackup:
            try mac.changeTheOpenPage()
            try await deleteDuringABackup(way, on: mac, at: now)
            #expect(!mac.drive.names().contains { $0.hasSuffix("/manifest") })
            try await mac.backUp(at: later)
        case .duringALaterBackup:
            try await mac.backUp()
            try mac.changeTheOpenPage()
            try await deleteDuringABackup(way, on: mac, at: later)
        case .whileDriveIsAway:
            try await mac.backUp()
            try mac.changeTheOpenPage()
            let names = mac.drive.names()
            mac.drive.onRequest { _, _ in .offline }
            try way.delete(on: mac)
            await #expect(throws: URLError.self) { try await mac.backUpRecordings() }
            await #expect(throws: URLError.self) { try await mac.fullBackup().sendDeletions() }
            mac.drive.onRequest { _, _ in nil }
            #expect(mac.drive.names() == names)
            #expect(try mac.database.hasDeletionsWaitingForBackup())
        case .twiceInARow:
            try await mac.backUp()
            try mac.changeTheOpenPage()
            try PersonDelete.menu(minutes: 5).delete(on: mac)
            try await mac.sendDeletions()
            try way.delete(on: mac)
        }
        try await mac.sendDeletions()

        let gone = try before.subtracting(mac.files())
        #expect(!gone.isEmpty)
        let new = try await mac.restore()
        try await new.expectHolds(way.keptWords, without: way.goneWords, files: gone, sameAs: mac)
    }

    @Test func aPageThatWasOnlyStillOpenStaysGone() async throws {
        let rig = try DeleteRig()
        try rig.show("\(keptWord) recipe", title: "Recipe", at: -3_000)
        try rig.show("\(openWord) diary entry", at: -2_000)
        let mac = try DriveMac(folder: rig.folder, keyStore: rig.keys, database: rig.database)
        try await mac.turnOnBackup()
        try await mac.backUp()

        #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 1)
        try await mac.sendDeletions()

        let new = try await mac.restore()
        try await new.expectHolds([keptWord], without: [openWord], files: [], sameAs: mac)
    }

    @Test func everyPartOfALongWindowStaysGone() async throws {
        let rig = try DeleteRig()
        try rig.show("\(keptWord) recipe", title: "Recipe", at: -3_000)
        for step in 0..<3 {
            let lines = ((step * 3)..<(step * 3 + 1_000)).map { "\(openWord) item\($0)" }
            try rig.show(
                lines.joined(separator: "\n"),
                title: "zsh",
                app: "Terminal",
                newestPart: true,
                at: -2_500 + Double(step) * 100
            )
        }
        try #require(try rig.texts().count == 4)
        let mac = try DriveMac(folder: rig.folder, keyStore: rig.keys, database: rig.database)
        try await mac.turnOnBackup()
        try await mac.backUp()

        #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 3)
        try await mac.sendDeletions()

        let new = try await mac.restore()
        try await new.expectHolds([keptWord], without: [openWord], files: [], sameAs: mac)
    }

    @Test func textThatGotTooOldGoesAgainAtTheFirstCleanup() async throws {
        let mac = try DriveMac()
        try mac.choose(settings: #"{"storage": {"textRetentionDays": 30}}"#)
        try mac.addPage("dorvexplin", at: ago(days: 29))
        try mac.addWords("dorvexplin", at: ago(days: 29))
        try mac.addRecallWindow("dorvexplin", at: ago(days: 29).addingTimeInterval(30))
        try mac.addRecallWindow("mulkrantho", at: ago(days: 10))
        try mac.addPage(keptWord, at: ago(days: 1))
        try mac.addVideo(at: ago(days: 1))
        try await mac.turnOnBackup()
        try await mac.backUp()
        let before = try mac.files()
        let later = now.addingTimeInterval(2 * day)

        #expect(try mac.cleanUp(at: later).textRecords > 0)
        try await mac.sendDeletions()
        let gone = try before.subtracting(mac.files())
        #expect(gone.count == 2)

        let new = try await mac.restore()
        #expect(try !new.database.moments.search("dorvexplin").isEmpty)
        #expect(try new.cleanUp(at: later).textRecords > 0)
        try await new.expectHolds(
            [keptWord],
            without: ["dorvexplin", "mulkrantho"],
            files: gone,
            sameAs: mac
        )
    }

    @Test func picturesOfRecallsWindowsGoAgainAtTheFirstCleanup() async throws {
        let mac = try DriveMac()
        try mac.choose(settings: #"{"visualRecord": {"retentionDays": 14}}"#)
        try mac.addPage(keptWord, at: ago(days: 6))
        try mac.addVideo(at: ago(days: 6))
        try mac.addRecallWindow(keptWord, at: ago(days: 6).addingTimeInterval(30))
        try await mac.turnOnBackup()
        try await mac.backUp()
        let before = try mac.files()
        let later = now.addingTimeInterval(2 * day)

        try mac.cleanUp(at: later)
        try await mac.sendDeletions()
        let gone = try before.subtracting(mac.files())
        #expect(gone.count == 1)

        let new = try await mac.restore()
        #expect(try new.files() == before)
        try new.cleanUp(at: later)
        try await new.expectHolds([keptWord], without: [], files: gone, sameAs: mac)
    }
}

private enum RecordingCleanup: CaseIterable, Sendable {
    case tooOld, overTheLimit
}

private func storageLimit(
    on mac: DriveMac,
    deletesText: Bool,
    removing part: (StoreSizes) -> Int64
) throws -> RetentionPolicy {
    _ = try mac.database.purgeDeletedContent()
    let sizes = try StorageUsage.measure(
        dataDirectory: mac.folder,
        database: mac.database,
        now: now,
        growth: false
    ).sizes
    return RetentionPolicy(
        videoDays: 3_650,
        audioDays: 3_650,
        textDays: 3_650,
        budgetBytes: sizes.total - sizes.backups - part(sizes),
        deletesOldTextWhenFull: deletesText
    )
}

@Suite struct DeletedHistoryThatMustNotComeBackTests {
    @Test(arguments: [true, false])
    func soundThatAPauseDropped(driveHeardOfIt: Bool) async throws {
        let mac = try DriveMac()
        try mac.fill()
        let sound = try mac.addSound("spoken before the pause", at: ago(minutes: 1))
        try await mac.turnOnBackup()
        try await mac.backUp()
        #expect(try mac.onDrive().contains(sound.file))
        let (folder, media) = (mac.folder, mac.media)
        let saver = AudioSegmentSaver(
            database: mac.database,
            mediaFiles: LazyMediaFiles { media },
            workFolder: folder.appendingPathComponent("work")
        )

        saver.delete(segments: [try #require(sound.identity)])
        #expect(try !mac.files().contains(sound.file))
        if driveHeardOfIt { try await mac.backUpRecordings() }
        try await mac.fullBackup().sendDeletions()

        let new = try await mac.restore()
        #expect(try !new.files().contains(sound.file))
        if !driveHeardOfIt { try await new.leaveTheOldMacBehind() }
        try await new.expectCannotPlay(sound.file)
    }

    @Test func aDeletedRecordingOnDriveWhenOnlyTheBackupHeardOfIt() async throws {
        let mac = try DriveMac()
        try mac.fill()
        try await mac.turnOnBackup()
        try await mac.backUp()
        let before = try mac.files()
        try PersonDelete.menu(minutes: 15).delete(on: mac)
        try await mac.fullBackup().sendDeletions()
        let gone = try before.subtracting(mac.files())
        #expect(!gone.isEmpty)

        let new = try await mac.restore()
        #expect(try new.files().isDisjoint(with: gone))
        try await new.leaveTheOldMacBehind()
        for file in gone { try await new.expectCannotPlay(file) }
        #expect(try new.onDrive() == new.files())
    }

    @Test(arguments: RecordingCleanup.allCases)
    fileprivate func recordingsThatCleanupRemoved(why: RecordingCleanup) async throws {
        let mac = try DriveMac()
        try mac.choose(
            settings: #"{"visualRecord": {"retentionDays": 7}, "audio": {"retentionDays": 7}}"#
        )
        try mac.addPage(keptWord, at: ago(days: 6))
        try mac.addVideo(at: ago(days: 6), bytes: 3_000_000)
        if why == .tooOld {
            let time = ago(days: 6)
            try mac.addWords(keptWord, at: time, from: mac.addSound(keptWord, at: time))
        }
        try await mac.turnOnBackup()
        try await mac.backUp()
        let before = try mac.files()
        var limit: RetentionPolicy?
        if why == .overTheLimit {
            limit = try storageLimit(on: mac, deletesText: false) { _ in 1_000_000 }
        }
        let later = why == .tooOld ? now.addingTimeInterval(2 * day) : now

        try mac.cleanUp(at: later, policy: limit)
        try #require(try mac.files().isEmpty)
        try await mac.backUpRecordings()
        #expect(try mac.onDrive().isEmpty)

        let new = try await mac.restore()
        let player = try #require(try new.fullBackup().player())
        for file in before {
            await #expect(throws: RestoreError.notOnDrive(file)) {
                _ = try await player.restore(file)
            }
        }
        try new.cleanUp(at: later, policy: limit)
        if why == .tooOld { #expect(try new.files().isDisjoint(with: before)) }
    }

    @Test func textThatTheStorageLimitRemovedGoesWithTheNextBackup() async throws {
        let mac = try DriveMac()
        for index in 0..<40 {
            let words = (0..<1_500).map { "word\(($0 * 7_919 + index * 104_729) % 900_000)" }
            try mac.database.moments.insert(
                Moment(
                    timestamp: ago(days: 4).addingTimeInterval(Double(index) * 60),
                    appName: "Notes",
                    bundleID: "com.example.notes",
                    windowTitle: index == 0 ? "dorvexplin" : "Page \(index)",
                    text: words.joined(separator: " "),
                    source: .accessibility
                )
            )
        }
        try mac.addVideo(at: ago(minutes: 60), bytes: 6_000_000)
        try await mac.turnOnBackup()
        try await mac.backUp()
        let limit = try storageLimit(on: mac, deletesText: true) { $0.text / 4 }

        let report = try mac.cleanUp(at: now, policy: limit)
        try #require((report.budget?.textRecords ?? 0) > 0)
        try #require(try mac.database.moments.search("dorvexplin").isEmpty)
        try await mac.backUp(at: now.addingTimeInterval(day))

        let new = try await mac.restore()
        #expect(try new.database.moments.search("dorvexplin").isEmpty)
        #expect(try new.database.moments.count() == mac.database.moments.count())
    }

    @Test func textThatAShorterSettingRemovedAfterTheBackup() async throws {
        let mac = try DriveMac()
        try mac.choose(settings: #"{"storage": {"textRetentionDays": 90}}"#)
        try mac.addPage("dorvexplin", at: ago(days: 20))
        try mac.addPage(keptWord, at: ago(days: 1))
        try await mac.turnOnBackup()
        try await mac.backUp()
        try mac.choose(settings: #"{"storage": {"textRetentionDays": 7}}"#)
        #expect(try mac.cleanUp(at: now).textRecords > 0)
        try #require(try mac.database.moments.search("dorvexplin").isEmpty)
        #expect(try mac.fullBackup().isDue(now: now.addingTimeInterval(1)))
        try await mac.backUp(at: now.addingTimeInterval(1))

        let new = try await mac.restore()
        #expect(try new.database.moments.search("dorvexplin").isEmpty)
    }
}
