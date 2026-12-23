import Foundation
import RecallCore
import Testing
import os

@testable import RecallStorage

private struct CoverageRegressionRig {
    let folder: URL
    let database: RecallDatabase
    let other: RecallDatabase
    let files: EncryptedFileStore
    let lazy: LazyMediaFiles
    let session = CaptureSessionID()

    init() throws {
        folder = try makeTemporaryFolder("storage-coverage-regression")
        let keys = InMemoryKeyStore()
        database = try RecallDatabase.open(in: folder, keyStore: keys)
        other = try RecallDatabase.open(in: folder, keyStore: keys)
        try HistoryStart.mark(database.fileURL, at: Date(timeIntervalSince1970: 1_600_000_000))
        let store = try EncryptedFileStore(
            dataDirectory: folder,
            key: DatabaseKey.random(),
            playbackFolder: folder.appendingPathComponent("playback")
        )
        files = store
        lazy = LazyMediaFiles { store }
    }

    var coverage: MediaFolder { CoverageFiles(dataDirectory: folder).folder }

    func at(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_800_000_000 + seconds)
    }

    func writer(_ retry: BusyRetry = BusyRetry(attempts: 1)) -> CoverageWriter {
        CoverageWriter(database: database, files: lazy, busyRetry: retry)
    }

    func reader(hiding filter: ShareFilter? = nil) -> CoverageReader {
        CoverageReader(database: filter.map(database.hiding) ?? database, files: lazy)
    }

    func sweep(_ database: RecallDatabase) -> MediaSweep {
        MediaSweep(
            database: database,
            mediaFolder: files.folder,
            playbackFolder: folder.appendingPathComponent("playback")
        )
    }

    func page(of witness: String) throws -> URL {
        try coverage.url(for: try #require(CoverageFiles.pagePath(forWitness: witness)))
    }

    func slot(
        _ second: TimeInterval,
        from start: TimeInterval,
        restriction: FrameRestriction = .shareable,
        apps: VisibleApps? = nil
    ) -> CoverageSlot {
        CoverageSlot(
            start: at(second),
            end: at(second + 0.5),
            state: .fresh(offsetMilliseconds: Int((second - start) * 1_000), source: .stream),
            restriction: restriction,
            apps: apps
        )
    }

    func shareable(from start: TimeInterval, apps: VisibleApps? = nil) throws -> VideoSegment {
        let path = try files.write(
            Data("a movie".utf8),
            kind: .video,
            startedAt: at(start),
            fileExtension: "mp4"
        )
        let saved = try database.insertVideo(
            VideoSegment(
                displayID: 1,
                file: path,
                startedAt: at(start),
                endedAt: at(start + 300),
                bytes: try EncryptedFileStore.size(of: files.folder.url(for: path)),
                width: 64,
                height: 36
            ),
            frames: [PendingFrame(capturedAt: at(start + 1), offsetMilliseconds: 1_000)]
        )
        let evidence = SegmentEvidence(
            session: session,
            slots: [slot(start + 1, from: start, apps: apps)],
            attribution: .captureFilter
        )
        try writer().attest(saved, evidence: evidence)
        return saved
    }

    @discardableResult
    func localOnly(from start: TimeInterval, apps: VisibleApps? = nil) throws -> LocalOnlyMovie {
        try writer().saveLocalOnly(
            movie: Data("local pixels".utf8),
            displayID: 1,
            startedAt: at(start),
            endedAt: at(start + 300),
            width: 64,
            height: 36,
            evidence: SegmentEvidence(
                session: session,
                slots: [
                    slot(
                        start + 1,
                        from: start,
                        restriction: .localOnly(.addressUnknown),
                        apps: apps
                    )
                ]
            )
        )
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@Test func aLocalOnlyMovieThatCannotBeSavedIsCountedAsLost() throws {
    let rig = try CoverageRegressionRig()
    defer { rig.remove() }
    rig.database.database.setBusyTimeout(milliseconds: 0)
    try rig.other.database.execute("BEGIN IMMEDIATE")

    #expect(throws: StorageError.self) { try rig.localOnly(from: 0) }

    try rig.other.database.execute("COMMIT")
    #expect(MediaLossLog(dataDirectory: rig.folder).entries().count == 1)
    #expect(MediaSweep.files(under: rig.coverage.root).isEmpty)
    #expect(try rig.database.mediaFilePaths().isEmpty)
}

@Test func aNoteAboutAPauseSurvivesASweepBeforeItsRow() throws {
    let rig = try CoverageRegressionRig()
    defer { rig.remove() }
    rig.database.database.setBusyTimeout(milliseconds: 0)
    try rig.other.database.execute("BEGIN IMMEDIATE")
    let swept = OSAllocatedUnfairLock<Int?>(initialState: nil)
    let (other, sweep) = (rig.other, rig.sweep(rig.other))
    let afterSleep = Date().addingTimeInterval(9 * 3_600)
    let writer = rig.writer(
        BusyRetry(attempts: 2) {
            try? other.database.execute("COMMIT")
            let report = try? sweep.run(now: afterSleep)
            swept.withLock { $0 = report?.removed }
        }
    )

    try writer.record(
        gaps: [CoverageSlot(start: rig.at(0), end: rig.at(5), state: .blocked(.away))],
        displayID: 1,
        session: rig.session
    )

    #expect(swept.withLock { $0 } == 0)
    let spans = try rig.reader().coverage(from: rig.at(0), to: rig.at(5), displayID: 1)
    #expect(spans.map(\.answer) == [.blocked(.away)])
}

@Test func aCoverageFileWithoutARowGoesTwoMinutesAfterItWasWritten() throws {
    let rig = try CoverageRegressionRig()
    defer { rig.remove() }
    let now = rig.at(10_000)
    func leave(_ age: TimeInterval) throws -> String {
        let witness = rig.files.folder.newRelativePath(
            kind: .video,
            date: rig.at(0),
            fileExtension: "mp4"
        )
        let page = try rig.page(of: witness)
        try FileManager.default.createDirectory(
            at: page.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("page".utf8).write(to: page)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-age)],
            ofItemAtPath: page.path
        )
        return page.path
    }
    let fresh = try leave(60)
    let old = try leave(300)

    let report = try rig.sweep(rig.database).run(now: now)

    #expect(report.removed == 1)
    #expect(FileManager.default.fileExists(atPath: fresh))
    #expect(!FileManager.default.fileExists(atPath: old))
}

@Test(arguments: [(1.2, true), (1.6, false)])
func aTimedHideCoversTheWholePictureItStartsIn(begins: TimeInterval, hides: Bool) throws {
    let rig = try CoverageRegressionRig()
    defer { rig.remove() }
    try rig.database.moments.insert(
        makeMoment("visible", bundleID: "com.allowed", at: rig.at(0).timeIntervalSince1970)
    )
    let apps = VisibleApps(bundleIDs: ["com.hidden"], browserWindows: 0)
    _ = try rig.shareable(from: 0, apps: apps)
    try rig.localOnly(from: 1_000, apps: apps)
    let frame = try #require(
        try rig.database.video.frames(from: rig.at(0), to: rig.at(10)).first
    )
    let filter = ShareFilter(
        intervals: [begins, 1_000 + begins].map {
            AppHideInterval(bundleID: "com.hidden", start: rig.at($0), end: rig.at($0 + 5))
        }
    )

    let reader = rig.reader(hiding: filter)

    let verdict = try reader.shareVerdict(for: frame)
    let isAllowed = if case .allowed = verdict { true } else { false }
    #expect(isAllowed == !hides)
    #expect((verdict == .refused(.hidden)) == hides)
    let local = try reader.localOnlyFrames(from: rig.at(1_000), to: rig.at(1_300))
    #expect(local.isEmpty == hides)
}

@Test func aRepeatOfADamagedSampleIsNotCalledDeleted() throws {
    let rig = try CoverageRegressionRig()
    defer { rig.remove() }
    let sample = try rig.shareable(from: 0)
    try rig.writer().record(
        gaps: [
            CoverageSlot(
                start: rig.at(400),
                end: rig.at(450),
                state: .unchanged(since: rig.at(1))
            )
        ],
        displayID: 1,
        session: rig.session
    )
    func answers() throws -> [CoverageAnswer] {
        try rig.reader().coverage(from: rig.at(400), to: rig.at(450), displayID: 1).map(\.answer)
    }
    let intact = try answers()
    guard intact.count == 1, case .kept(let evidence) = intact[0] else {
        Issue.record("the intact sample must answer for its repeat, got \(intact)")
        return
    }
    #expect(evidence.capturedAt == rig.at(1))

    let page = try rig.page(of: sample.file)
    try Data("junk".utf8).write(to: page)
    #expect(try answers() == [.unknown(.unreadable)])

    try FileManager.default.removeItem(at: page)
    #expect(try answers() == [.unknown(.noRecord)])
}

@Test(arguments: [(420.0, true), (460.0, false)])
func aTimedHideCoversTheWholeRepeatItStartsIn(begins: TimeInterval, hides: Bool) throws {
    let rig = try CoverageRegressionRig()
    defer { rig.remove() }
    try rig.database.moments.insert(
        makeMoment("visible", bundleID: "com.allowed", at: rig.at(0).timeIntervalSince1970)
    )
    let apps = VisibleApps(bundleIDs: ["com.hidden"], browserWindows: 0)
    _ = try rig.shareable(from: 0, apps: apps)
    try rig.writer().record(
        gaps: [
            CoverageSlot(
                start: rig.at(400),
                end: rig.at(450),
                state: .unchanged(since: rig.at(1)),
                apps: apps
            )
        ],
        displayID: 1,
        session: rig.session
    )
    let filter = ShareFilter(
        intervals: [
            AppHideInterval(
                bundleID: "com.hidden",
                start: rig.at(begins),
                end: rig.at(begins + 10)
            )
        ]
    )

    let answers = try rig.reader(hiding: filter)
        .coverage(from: rig.at(400), to: rig.at(450), displayID: 1).map(\.answer)

    #expect(answers.count == 1)
    #expect((answers == [.unknown(.hidden)]) == hides)
    let isKept = if case .kept = answers.first { true } else { false }
    #expect(isKept == !hides)
}
