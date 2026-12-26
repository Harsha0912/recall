import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let base = Date(timeIntervalSince1970: 1_800_000_000)

private struct DeleteRegressionRig {
    let folder: URL
    let database: RecallDatabase
    let files: EncryptedFileStore

    init() throws {
        folder = try makeTemporaryFolder("storage-delete-regression")
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        files = try EncryptedFileStore(
            dataDirectory: folder,
            key: DatabaseKey.random(),
            playbackFolder: folder.appendingPathComponent("playback")
        )
    }

    var media: MediaFolder { files.folder }

    func pendingVideo(frames seconds: [TimeInterval]) throws -> URL {
        let path = try files.write(
            Data(repeating: 4, count: 4_000),
            kind: .video,
            startedAt: base,
            fileExtension: "mp4"
        )
        let movie = try media.url(for: path)
        let segment = VideoSegment(
            displayID: 1,
            file: path,
            startedAt: base,
            endedAt: base + 400,
            bytes: try EncryptedFileStore.size(of: movie),
            width: 64,
            height: 36
        )
        let frames = seconds.map {
            PendingFrame(capturedAt: base + $0, offsetMilliseconds: Int($0 * 1_000))
        }
        try PendingMediaRows.keep(.video(segment, frames: frames), in: files)
        let note = try media.url(for: PendingMediaRows.sidecarPath(for: path))
        for file in [movie, note] {
            try FileManager.default.setAttributes(
                [.modificationDate: base + 400],
                ofItemAtPath: file.path
            )
        }
        return movie
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@Test(.enabled(if: geteuid() != 0))
func aDeleteThatCannotListADayFolderIsRolledBack() throws {
    let rig = try DeleteRegressionRig()
    defer { rig.remove() }
    let movie = try rig.pendingVideo(frames: [0.5])
    let day = movie.deletingLastPathComponent().path
    let pin = try rig.database.pins.insert(Pin(time: base + 200, app: "Notes", title: "Fixture"))
    func allow(_ mode: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: day)
    }
    try allow(0o300)
    defer { try? allow(0o700) }

    #expect(throws: (any Error).self) {
        try rig.database.deleteRecords(
            from: base + 100,
            to: .distantFuture,
            discardPendingIn: rig.media
        )
    }

    #expect(try rig.database.pins.newest() == [pin])
    try allow(0o700)
    #expect(PendingMediaRows.count(in: rig.media) == 1)
    let deleted = try rig.database.deleteRecords(
        from: base + 100,
        to: .distantFuture,
        discardPendingIn: rig.media
    )
    #expect(deleted.pendingFilesDeleted == 2)
    #expect(PendingMediaRows.count(in: rig.media) == 0)
    #expect(!FileManager.default.fileExists(atPath: movie.path))
    #expect(try rig.database.pins.newest().isEmpty)
}

@Test func aDeletedPageKeepsItsPicturesPrivateWhenTheyAreSavedLater() throws {
    let rig = try DeleteRegressionRig()
    defer { rig.remove() }
    let page = Moment(
        timestamp: base,
        appName: "Vault",
        bundleID: "com.example.Vault",
        windowTitle: "Orchid ledger",
        text: "orchid numbers",
        source: .accessibility
    )
    try rig.database.moments.insert(page)
    for second in stride(from: 0.0, through: 1_100, by: 10) {
        rig.database.moments.frontPages.saw(page.id, at: base + second)
    }
    _ = try rig.pendingVideo(frames: [0.5, 300])

    let deleted = try rig.database.deleteRecords(
        from: base + 1_000,
        to: .distantFuture,
        discardPendingIn: rig.media
    )

    #expect(deleted.moments == 1)
    #expect(deleted.pendingFilesDeleted == 0)
    let left = try rig.database.moments.moments(from: .distantPast, to: .distantFuture)
    #expect(left.map(\.id) == [page.id])
    #expect(left.map(\.isEmptied) == [true])
    let recovery = PendingMediaRows.recover(into: rig.database, files: rig.files)
    #expect(recovery.recovered == 1)
    #expect(try rig.database.video.frameCount() == 2)
    let shared = rig.database.hiding(ShareFilter()).video
    #expect(try shared.frames(from: .distantPast, to: .distantFuture).isEmpty)
}

@Test func videoOfADeletedRecallWindowTakesItsCoveragePage() throws {
    let rig = try DeleteRegressionRig()
    defer { rig.remove() }
    try rig.database.moments.insert(
        Moment(
            timestamp: base,
            appName: "Notes",
            bundleID: "com.apple.Notes",
            windowTitle: "Original",
            text: "original",
            source: .accessibility,
            updatedAt: base + 100
        )
    )
    let copy = Moment(
        timestamp: base + 900,
        appName: OwnApp.name,
        bundleID: OwnApp.bundleID,
        windowTitle: "Search",
        text: "original",
        source: .accessibility,
        updatedAt: base + 930
    )
    try rig.database.moments.insert(copy)
    let file = rig.media.newRelativePath(kind: .video, date: base, fileExtension: "mp4")
    let stored = try #require(CoverageFiles.pagePath(forWitness: file))
    let page = try CoverageFiles(dataDirectory: rig.folder).folder.url(for: stored)
    try FileManager.default.createDirectory(
        at: page.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data("page".utf8).write(to: page)
    _ = try rig.database.insertVideo(
        VideoSegment(
            displayID: 1,
            file: file,
            startedAt: base + 902,
            endedAt: base + 934,
            bytes: 10,
            width: 64,
            height: 36
        ),
        frames: [PendingFrame(capturedAt: base + 902, offsetMilliseconds: 0)],
        showing: [copy.id]
    )

    let deleted = try rig.database.deleteRecords(from: base + 50, to: base + 60)

    #expect(deleted.copyFiles == [file])
    #expect(!FileManager.default.fileExists(atPath: page.path))
}
