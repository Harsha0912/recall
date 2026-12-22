import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private struct RecoveryRig {
    let folder: URL
    let keyStore = InMemoryKeyStore()
    let database: RecallDatabase
    let files: EncryptedFileStore
    let now = Date()

    init() throws {
        folder = try makeTemporaryFolder("recovery-read-errors")
        database = try RecallDatabase.open(in: folder, keyStore: keyStore)
        try HistoryStart.mark(database.fileURL, at: Date(timeIntervalSince1970: 1_600_000_000))
        files = try EncryptedFileStore(
            dataDirectory: folder,
            key: DatabaseKey.random(),
            playbackFolder: folder.appendingPathComponent("playback")
        )
    }

    var media: MediaFolder { MediaFolder(dataDirectory: folder) }

    func sweep(files other: EncryptedFileStore? = nil) throws -> MediaSweepReport {
        let files = other ?? files
        return try MediaSweep(
            database: database,
            mediaFolder: media,
            playbackFolder: folder.appendingPathComponent("playback"),
            mediaFiles: LazyMediaFiles { files }
        ).run(now: now)
    }

    func pending(_ kind: MediaKind) throws -> Pending {
        let path = try files.write(
            Data(repeating: 7, count: 4_000),
            kind: kind,
            startedAt: now,
            fileExtension: kind == .audio ? "m4a" : "mp4"
        )
        let url = folder.appendingPathComponent(path)
        let row = Self.row(kind, path: path, bytes: try EncryptedFileStore.size(of: url), at: now)
        try PendingMediaRows.keep(row, in: files)
        let note = folder.appendingPathComponent(PendingMediaRows.sidecarPath(for: path))
        let pending = Pending(path: path, row: row, movie: url, note: note)
        try age(pending)
        return pending
    }

    static func row(_ kind: MediaKind, path: String, bytes: Int, at now: Date) -> MediaRow {
        switch kind {
        case .audio:
            .audio(
                AudioSegment(
                    stream: .mic,
                    file: path,
                    startedAt: now,
                    endedAt: now.addingTimeInterval(5),
                    bytes: bytes
                )
            )
        case .video:
            .video(
                VideoSegment(
                    displayID: 1,
                    file: path,
                    startedAt: now,
                    endedAt: now.addingTimeInterval(5),
                    bytes: bytes,
                    width: 64,
                    height: 36
                ),
                frames: [PendingFrame(capturedAt: now, offsetMilliseconds: 0)]
            )
        }
    }

    func age(_ pending: Pending) throws {
        for url in [pending.movie, pending.note] {
            try FileManager.default.setAttributes(
                [.modificationDate: now.addingTimeInterval(-3_600)],
                ofItemAtPath: url.path
            )
        }
    }

    func allow(_ url: URL, _ mode: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func lossesLogged() -> Int { MediaLossLog(dataDirectory: folder).entries().count }

    func cleanUp() { try? FileManager.default.removeItem(at: folder) }
}

private struct Pending {
    let path: String
    let row: MediaRow
    let movie: URL
    let note: URL
}

enum Unreadable: CaseIterable, Sendable {
    case note, recording
}

@Suite struct RecoveryReadErrorTests {
    @Test(arguments: MediaKind.allCases, Unreadable.allCases)
    func aBriefReadErrorKeepsTheRecordingForTheNextTry(kind: MediaKind, what: Unreadable) throws {
        let rig = try RecoveryRig()
        defer { rig.cleanUp() }
        let pending = try rig.pending(kind)
        let blocked = what == .note ? pending.note : pending.movie
        try rig.allow(blocked, 0)

        let first = try rig.sweep()
        #expect(rig.exists(pending.note))
        #expect(rig.exists(pending.movie))
        #expect(first.recovered == 0)
        #expect(first.lost == 0)
        #expect(first.unread == 1)
        #expect(rig.lossesLogged() == 0)

        if rig.exists(blocked) { try rig.allow(blocked, 0o600) }
        #expect(try rig.sweep().recovered == 1)
        #expect(try rig.database.mediaFilePaths() == [pending.path])
        #expect(rig.exists(pending.movie))
        #expect(!rig.exists(pending.note))
    }

    @Test(arguments: MediaKind.allCases)
    func anUnavailableOrWrongKeyLosesNothing(kind: MediaKind) throws {
        let rig = try RecoveryRig()
        defer { rig.cleanUp() }
        let pending = try rig.pending(kind)
        let locked = MediaSweep(
            database: rig.database,
            mediaFolder: rig.media,
            playbackFolder: rig.folder.appendingPathComponent("playback"),
            mediaFiles: LazyMediaFiles { throw CocoaError(.fileReadUnknown) }
        )
        let first = try locked.run(now: rig.now)
        #expect(first.errors.count == 1)
        #expect(first.unread == 1)
        #expect(first.lost == 0)
        let wrong = try EncryptedFileStore(dataDirectory: rig.folder, key: DatabaseKey.random())
        #expect(try rig.sweep(files: wrong).unread == 1)
        #expect(rig.exists(pending.note))
        #expect(rig.exists(pending.movie))
        #expect(rig.lossesLogged() == 0)
        #expect(try rig.sweep().recovered == 1)
        #expect(try rig.database.mediaFilePaths() == [pending.path])
    }

    @Test(arguments: MediaKind.allCases)
    func aDamagedNoteKeepsAnIntactRecording(kind: MediaKind) throws {
        let rig = try RecoveryRig()
        defer { rig.cleanUp() }
        let pending = try rig.pending(kind)
        try Data("not a note".utf8).write(to: pending.note)
        try rig.age(pending)
        for _ in 0..<2 {
            let report = try rig.sweep()
            #expect(report.unread == 1)
            #expect(report.lost == 0)
            #expect(report.removed == 0)
        }
        #expect(rig.exists(pending.movie))
        #expect(rig.lossesLogged() == 0)
    }

    enum Damage: CaseIterable, Sendable {
        case missing, cutShort, changed, missingWithDamagedNote, cutShortWithDamagedNote
    }

    @Test(arguments: MediaKind.allCases, Damage.allCases)
    func aMissingOrDamagedRecordingIsGivenUpOnce(kind: MediaKind, damage: Damage) throws {
        let rig = try RecoveryRig()
        defer { rig.cleanUp() }
        let pending = try rig.pending(kind)
        switch damage {
        case .missing, .missingWithDamagedNote:
            try FileManager.default.removeItem(at: pending.movie)
        case .cutShort, .cutShortWithDamagedNote:
            let handle = try FileHandle(forWritingTo: pending.movie)
            try handle.truncate(atOffset: 10)
            try handle.close()
        case .changed:
            var bytes = try Data(contentsOf: pending.movie)
            bytes[bytes.count - 1] ^= 1
            try bytes.write(to: pending.movie)
        }
        if damage == .missingWithDamagedNote || damage == .cutShortWithDamagedNote {
            try Data("not a note".utf8).write(to: pending.note)
        }
        for url in [pending.movie, pending.note] where rig.exists(url) {
            try FileManager.default.setAttributes(
                [.modificationDate: rig.now.addingTimeInterval(-3_600)],
                ofItemAtPath: url.path
            )
        }

        let report = try rig.sweep()
        #expect(report.lost == 1)
        #expect(report.unread == 0)
        #expect(!rig.exists(pending.note))
        #expect(!rig.exists(pending.movie))
        #expect(try rig.sweep() == MediaSweepReport())
        #expect(rig.lossesLogged() == 1)
        #expect(try rig.database.mediaFilePaths().isEmpty)
    }

    @Test(arguments: MediaKind.allCases)
    func aRestartPartWayThroughSavesTheRecordingOnce(kind: MediaKind) throws {
        let rig = try RecoveryRig()
        defer { rig.cleanUp() }
        let pending = try rig.pending(kind)
        try rig.database.insert(pending.row)
        try rig.allow(pending.movie, 0)
        #expect(try rig.sweep().lost == 0)
        #expect(rig.exists(pending.movie))
        try rig.allow(pending.movie, 0o600)
        _ = try rig.sweep()
        #expect(!rig.exists(pending.note))
        #expect(rig.exists(pending.movie))
        let audio = try rig.database.audioSegments.segments(from: .distantPast, to: .distantFuture)
        let video = try rig.database.video.segments(from: .distantPast, to: .distantFuture)
        #expect(audio.count + video.count == 1)
    }

    @Test(arguments: MediaKind.allCases, Unreadable.allCases)
    func aReadErrorWhileWaitingForTheDatabaseIsCounted(kind: MediaKind, what: Unreadable) throws {
        let rig = try RecoveryRig()
        defer { rig.cleanUp() }
        let pending = try rig.pending(kind)
        let other = try RecallDatabase.open(in: rig.folder, keyStore: rig.keyStore)
        rig.database.database.setBusyTimeout(milliseconds: 0)
        try other.database.execute("BEGIN IMMEDIATE")
        let target = what == .note ? pending.note.path : pending.movie.path
        let later = rig.now.addingTimeInterval(-7_200)
        let report = PendingMediaRows.recover(
            into: rig.database,
            files: rig.files,
            busyRetry: BusyRetry(attempts: 2) {
                let change: [FileAttributeKey: Any] =
                    what == .note ? [.posixPermissions: 0] : [.modificationDate: later]
                try? FileManager.default.setAttributes(change, ofItemAtPath: target)
                try? other.database.execute("COMMIT")
            }
        )
        #expect(report == MediaRecoveryReport(unread: 1))
        try rig.allow(pending.note, 0o600)
        #expect(try rig.sweep().recovered == 1)
        #expect(try rig.database.mediaFilePaths() == [pending.path])
    }

    @Test(arguments: MediaKind.allCases)
    func aDamagedRecordingIsKeptWhileItsNoteCannotProveTheKey(kind: MediaKind) throws {
        let rig = try RecoveryRig()
        defer { rig.cleanUp() }
        let pending = try rig.pending(kind)
        let handle = try FileHandle(forWritingTo: pending.movie)
        try handle.truncate(atOffset: 1_000)
        try handle.close()
        try rig.allow(pending.note, 0)
        #expect(try rig.sweep().unread == 1)
        #expect(rig.exists(pending.movie))
        try rig.allow(pending.note, 0o600)
        #expect(try rig.sweep().lost == 0)
        #expect(!rig.exists(pending.note))
        #expect(rig.exists(pending.movie))
        try FileManager.default.setAttributes(
            [.modificationDate: rig.now.addingTimeInterval(-3_600)],
            ofItemAtPath: pending.movie.path
        )
        #expect(try rig.sweep().lost == 1)
        #expect(!rig.exists(pending.movie))
        #expect(rig.lossesLogged() == 1)
    }

    @Test(arguments: MediaKind.allCases)
    func anIncompleteFolderListingNeverMakesAPendingRecordingLookLoose(kind: MediaKind) throws {
        let rig = try RecoveryRig()
        defer { rig.cleanUp() }
        let pending = try rig.pending(kind)
        let sweep = MediaSweep(database: rig.database, mediaFolder: rig.media)
        let movie = String(pending.path.dropFirst(MediaFolder.folderName.count + 1))
        let note = String(
            PendingMediaRows.sidecarPath(for: pending.path)
                .dropFirst(MediaFolder.folderName.count + 1)
        )
        #expect(sweep.isPending(movie, among: [movie]))
        #expect(sweep.isPending(note, among: [note]))
        try FileManager.default.removeItem(at: pending.note)
        #expect(!sweep.isPending(movie, among: [movie]))
    }

    @Test func aDeleteRemovesARecordingThatCouldNotBeRead() throws {
        let rig = try RecoveryRig()
        defer { rig.cleanUp() }
        let pending = [try rig.pending(.audio), try rig.pending(.video)]
        for item in pending { try rig.allow(item.note, 0) }
        #expect(try rig.sweep().unread == 2)
        _ = try rig.database.deleteRecords(
            from: rig.now.addingTimeInterval(-7_200),
            to: .distantFuture,
            discardPendingIn: rig.media
        )
        #expect(MediaSweep.files(under: rig.media.root).isEmpty)
        #expect(try rig.sweep() == MediaSweepReport())
        #expect(try rig.database.mediaFilePaths().isEmpty)
    }

    @Test func aDiscardedVideoThatCouldNotBeReadNeverComesBack() throws {
        let rig = try RecoveryRig()
        defer { rig.cleanUp() }
        let pending = try rig.pending(.video)
        try rig.allow(pending.movie, 0)
        #expect(try rig.sweep().unread == 1)
        let other = try RecallDatabase.open(in: rig.folder, keyStore: rig.keyStore)
        rig.database.database.setBusyTimeout(milliseconds: 0)
        try other.database.execute("BEGIN IMMEDIATE")
        let discarded = DiscardedVideo(dataDirectory: rig.folder)
        #expect(throws: StorageError.self) {
            try discarded.remove(pending.path, from: rig.database)
        }
        try other.database.execute("COMMIT")
        let report = try rig.sweep()
        #expect(report.recovered == 0)
        #expect(report.lost == 0)
        #expect(MediaSweep.files(under: rig.media.root).isEmpty)
        #expect(try rig.database.mediaFilePaths().isEmpty)
    }
}
