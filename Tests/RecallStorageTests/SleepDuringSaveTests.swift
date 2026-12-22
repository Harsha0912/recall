import Darwin
import Foundation
import RecallCore
import Testing
import os

@testable import RecallStorage

private struct SleepRig {
    let folder: URL
    let keyStore = InMemoryKeyStore()
    let saver: RecallDatabase
    let other: RecallDatabase
    let files: EncryptedFileStore
    let start = Date()

    init() throws {
        folder = try makeTemporaryFolder("sleep-during-save")
        saver = try RecallDatabase.open(in: folder, keyStore: keyStore)
        other = try RecallDatabase.open(in: folder, keyStore: keyStore)
        files = try EncryptedFileStore(dataDirectory: folder, key: DatabaseKey.random())
    }

    var media: MediaFolder { MediaFolder(dataDirectory: folder) }

    func sweepAfterWaking(hours: Double = 9) throws -> MediaSweepReport {
        let files = files
        return try MediaSweep(
            database: other,
            mediaFolder: media,
            playbackFolder: folder.appendingPathComponent("playback"),
            mediaFiles: LazyMediaFiles { files }
        ).run(now: start.addingTimeInterval(hours * 3_600))
    }

    func write(_ kind: MediaKind) throws -> MediaRow {
        let file = try files.write(
            Data(repeating: 7, count: 4_000),
            kind: kind,
            startedAt: start,
            fileExtension: kind == .audio ? "m4a" : "mp4"
        )
        let bytes = try EncryptedFileStore.size(of: media.url(for: file))
        let end = start.addingTimeInterval(5)
        switch kind {
        case .audio:
            return .audio(
                AudioSegment(
                    stream: .mic,
                    file: file,
                    startedAt: start,
                    endedAt: end,
                    bytes: bytes
                )
            )
        case .video:
            return .video(
                VideoSegment(
                    displayID: 1,
                    file: file,
                    startedAt: start,
                    endedAt: end,
                    bytes: bytes,
                    width: 64,
                    height: 36
                ),
                frames: [PendingFrame(capturedAt: start, offsetMilliseconds: 0)]
            )
        }
    }

    func isIntact(_ file: String) -> Bool { (try? files.forEachChunk(of: file) { _ in }) != nil }

    func cleanUp() { try? FileManager.default.removeItem(at: folder) }
}

@Suite struct SleepDuringSaveTests {
    @Test(arguments: MediaKind.allCases)
    func aSweepAfterWakingKeepsARecordingWhoseRowIsStillToCome(kind: MediaKind) throws {
        let rig = try SleepRig()
        defer { rig.cleanUp() }
        let row = try rig.write(kind)
        #expect(try rig.sweepAfterWaking().removed == 0)
        try rig.saver.insert(row)
        #expect(rig.isIntact(row.file))
        #expect(try rig.other.mediaFilePaths() == [row.file])
    }

    @Test(arguments: MediaKind.allCases)
    func aSweepAfterWakingKeepsARecordingWhoseNoteIsStillToCome(kind: MediaKind) throws {
        let rig = try SleepRig()
        defer { rig.cleanUp() }
        let row = try rig.write(kind)
        #expect(try rig.sweepAfterWaking().removed == 0)
        try PendingMediaRows.keep(row, in: rig.files)
        #expect(try rig.sweepAfterWaking().recovered == 1)
        #expect(rig.isIntact(row.file))
    }

    @Test(arguments: MediaKind.allCases)
    func aRecordingLeftByAnEndedSaveIsStillRemoved(kind: MediaKind) throws {
        let rig = try SleepRig()
        defer { rig.cleanUp() }
        let row = try rig.write(kind)
        UnsavedMedia.settle(row.file)
        #expect(try rig.sweepAfterWaking(hours: 0.1).removed == 0)
        #expect(try rig.sweepAfterWaking().removed == 1)
        #expect(!rig.isIntact(row.file))
    }

    @Test(arguments: MediaKind.allCases)
    func everyWayASaveEndsLetsGoOfTheFile(kind: MediaKind) throws {
        let rig = try SleepRig()
        defer { rig.cleanUp() }
        let saved = try rig.write(kind)
        #expect(UnsavedMedia.isHeld(saved.file))
        try rig.saver.insert(saved)
        #expect(!UnsavedMedia.isHeld(saved.file))
        let kept = try rig.write(kind)
        try PendingMediaRows.keep(kept, in: rig.files)
        #expect(!UnsavedMedia.isHeld(kept.file))
        let deleted = try rig.write(kind)
        try rig.files.delete(deleted.file)
        #expect(!UnsavedMedia.isHeld(deleted.file))
        let unnoted = try rig.write(kind)
        let note = try rig.media.url(for: PendingMediaRows.sidecarPath(for: unnoted.file))
        try Data().write(to: note)
        PendingMediaRows.keepOrRecordLoss(unnoted, in: rig.files)
        #expect(!UnsavedMedia.isHeld(unnoted.file))
    }

    @Test(arguments: MediaKind.allCases)
    func aRolledBackRowKeepsTheFileProtected(kind: MediaKind) throws {
        let rig = try SleepRig()
        defer { rig.cleanUp() }
        let row = try rig.write(kind)
        #expect(throws: CocoaError.self) {
            try rig.saver.inTransaction {
                try rig.saver.insert(row)
                throw CocoaError(.userCancelled)
            }
        }
        #expect(try rig.sweepAfterWaking().removed == 0)
        try rig.saver.insert(row)
        #expect(rig.isIntact(row.file))
    }

    @Test func anUnfinishedFileIsKeptWhileItsWriterIsAliveAndRemovedAfter() throws {
        let rig = try SleepRig()
        defer { rig.cleanUp() }
        let day = rig.media.root.appendingPathComponent("audio/2026-12-21", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let (partial, writer) = try UnsavedMedia.createLocked(in: day)
        #expect(try rig.sweepAfterWaking().removed == 0)
        #expect(FileManager.default.fileExists(atPath: partial.path))
        try writer.close()
        #expect(try rig.sweepAfterWaking().removed == 1)
        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }

    enum Ending: CaseIterable, Sendable {
        case row, note
    }

    @Test(arguments: MediaKind.allCases, Ending.allCases)
    func aSaveThatEndsWhileTheSweepIsRunningIsKept(kind: MediaKind, ending: Ending) throws {
        let rig = try SleepRig()
        defer { rig.cleanUp() }
        let row = try rig.write(kind)
        let report = try MediaSweep(database: rig.other, mediaFolder: rig.media)
            .run(now: rig.start.addingTimeInterval(9 * 3_600)) {
                switch ending {
                case .row: try rig.saver.insert(row)
                case .note: try PendingMediaRows.keep(row, in: rig.files)
                }
                #expect(!UnsavedMedia.isHeld(row.file))
            }
        #expect(report.removed == 0)
        #expect(report.errors.isEmpty)
        #expect(rig.isIntact(row.file))
    }

    @Test func aLocalOnlySaveThatEndsWhileTheSweepIsRunningIsKept() throws {
        let rig = try SleepRig()
        defer { rig.cleanUp() }
        let store = try CoverageStore(main: rig.files)
        let witness = rig.media.newRelativePath(
            kind: .video,
            date: rig.start,
            fileExtension: "mp4"
        )
        let local = try #require(CoverageFiles.localPath(forWitness: witness))
        try store.write(movie: Data("a movie".utf8), at: local, holdingFor: witness)
        let report = try MediaSweep(database: rig.other, mediaFolder: rig.media)
            .run(now: rig.start.addingTimeInterval(9 * 3_600)) {
                try rig.saver.video.insertSegment(
                    VideoSegment(
                        displayID: 1,
                        file: witness,
                        startedAt: rig.start,
                        endedAt: rig.start.addingTimeInterval(5),
                        bytes: 7,
                        width: 64,
                        height: 36
                    )
                )
                #expect(!UnsavedMedia.isHeld(witness))
            }
        #expect(report.removed == 0)
        #expect(try store.sealed.read(local) == Data("a movie".utf8))
    }

    @Test func aLocalOnlyMovieSurvivesASweepBeforeItsRow() throws {
        let rig = try SleepRig()
        defer { rig.cleanUp() }
        let files = rig.files
        let evidence = SegmentEvidence.localOnlyFrame(at: rig.start)
        rig.saver.database.setBusyTimeout(milliseconds: 0)
        try rig.other.database.execute("BEGIN IMMEDIATE")
        let swept = OSAllocatedUnfairLock<Int?>(initialState: nil)
        let (other, media, start) = (rig.other, rig.media, rig.start)
        let writer = CoverageWriter(
            database: rig.saver,
            files: LazyMediaFiles { files },
            busyRetry: BusyRetry(attempts: 2) {
                try? other.database.execute("COMMIT")
                let report = try? MediaSweep(database: other, mediaFolder: media)
                    .run(now: start.addingTimeInterval(9 * 3_600))
                swept.withLock { $0 = report?.removed }
            }
        )
        let movie = try writer.saveLocalOnly(
            movie: Data("a movie".utf8),
            displayID: 1,
            startedAt: rig.start,
            endedAt: rig.start.addingTimeInterval(5),
            width: 64,
            height: 36,
            evidence: evidence
        )
        #expect(swept.withLock { $0 } == 0)
        let store = try CoverageStore(main: rig.files)
        #expect(try store.sealed.read(movie.file) == Data("a movie".utf8))
        #expect(try rig.sweepAfterWaking().removed == 0)
    }

    enum Cleanup: CaseIterable, Sendable {
        case none, removesTheNewFile, isHoldingTheNewFile
    }

    @Test(arguments: Cleanup.allCases)
    func aCleanupBeforeTheLockMakesTheSaveUseAnotherFile(_ cleanup: Cleanup) throws {
        let folder = try makeTemporaryFolder("checked-lock")
        defer { try? FileManager.default.removeItem(at: folder) }
        var made: [URL] = []
        var held: Int32 = -1
        defer { if held >= 0 { Darwin.close(held) } }
        let (url, output) = try UnsavedMedia.createLocked(in: folder) { url in
            made.append(url)
            guard made.count == 1 else { return }
            switch cleanup {
            case .none: break
            case .removesTheNewFile:
                let removed = try UnsavedMedia.removeIfLoose(url) { true }
                #expect(removed)
            case .isHoldingTheNewFile:
                held = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
                #expect(flock(held, LOCK_EX | LOCK_NB) == 0)
            }
        }
        defer { try? output.close() }
        #expect(made.count == (cleanup == .none ? 1 : 2))
        #expect(url == made.last)
        if held >= 0 { #expect(Darwin.unlink(made[0].path) == 0) }
        let removedAfterLocking = try UnsavedMedia.removeIfLoose(url) { true }
        #expect(!removedAfterLocking)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func theLastFileIsLockedWhenACleanupTookAllTheOthers() throws {
        let folder = try makeTemporaryFolder("checked-lock")
        defer { try? FileManager.default.removeItem(at: folder) }
        var tries = 0
        let (url, output) = try UnsavedMedia.createLocked(in: folder) { url in
            tries += 1
            if tries < 5 {
                let removed = try UnsavedMedia.removeIfLoose(url) { true }
                #expect(removed)
            }
        }
        defer { try? output.close() }
        #expect(tries == 5)
        let removedAfterLocking = try UnsavedMedia.removeIfLoose(url) { true }
        #expect(!removedAfterLocking)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aCleanupThatTakesEveryNewFileCannotHoldUpASave() throws {
        let folder = try makeTemporaryFolder("checked-lock")
        defer { try? FileManager.default.removeItem(at: folder) }
        var tries = 0
        let (_, output) = try UnsavedMedia.createLocked(in: folder) { url in
            tries += 1
            _ = try UnsavedMedia.removeIfLoose(url) { true }
        }
        try output.close()
        #expect(tries == 5)
    }
}

extension SegmentEvidence {
    fileprivate static func localOnlyFrame(at start: Date) -> SegmentEvidence {
        SegmentEvidence(
            session: CaptureSessionID(),
            slots: [
                CoverageSlot(
                    start: start,
                    end: start.addingTimeInterval(1),
                    state: .fresh(offsetMilliseconds: 0, source: .stream),
                    restriction: .localOnly(.addressUnknown)
                )
            ]
        )
    }
}
