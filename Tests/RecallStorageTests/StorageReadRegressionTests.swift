import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let start = Date(timeIntervalSince1970: 1_800_000_000)

@Test func aPlaybackCopyNamesTheProcessThatMadeIt() throws {
    let folder = try makeTemporaryFolder("storage-playback-name")
    defer { try? FileManager.default.removeItem(at: folder) }
    let files = try EncryptedFileStore(
        dataDirectory: folder,
        key: DatabaseKey.random(),
        playbackFolder: folder.appendingPathComponent("playback")
    )
    let path = try files.write(
        Data("a movie".utf8),
        kind: .video,
        startedAt: start,
        fileExtension: "mov"
    )

    let copy = try files.decryptToTemporaryFile(path)

    let parts = copy.deletingPathExtension().lastPathComponent.split(separator: "_")
        .map(String.init)
    #expect(parts.count == 2)
    #expect(parts.first == "\(getpid())")
    #expect(parts.last.flatMap(UUID.init(uuidString:)) != nil)
}

@Test func playbackCleanupKeepsFilesThatOnlyLookLikeCopies() throws {
    let folder = try makeTemporaryFolder("storage-playback-kept")
    defer { try? FileManager.default.removeItem(at: folder) }
    let ended = pid_t.max
    let names = [
        "\(ended)_notes.txt", "0\(ended)_\(UUID().uuidString).mov",
        "\(ended)_\(UUID().uuidString)", "\(ended)_\(UUID().uuidString).",
    ]
    for name in names { try Data("x".utf8).write(to: folder.appendingPathComponent(name)) }

    let report = EncryptedFileStore.removeAbandonedPlayback(in: folder)

    #expect(report.removed == 0)
    #expect(report.errors.isEmpty)
    let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    #expect(left.sorted() == names.sorted())
}

@Test func aHiddenPictureBesideAnotherStillMakesItUnclear() throws {
    let database = try TempDatabase().openDatabase()
    let notes = makeMoment("garden", title: "Garden")
    let vault = makeMoment("keys", app: "Vault", bundleID: "com.example.Vault", title: "Vault")
    for moment in [notes, vault] { try database.moments.insert(moment) }
    let segment = try database.video.insertSegment(
        VideoSegment(
            displayID: 1,
            file: "media/video/day/unclear.mp4.enc",
            startedAt: start,
            endedAt: start + 60,
            bytes: 10,
            width: 64,
            height: 36
        )
    )
    let segmentID = try #require(segment.id)
    func add(_ milliseconds: Int, showing moment: Moment) throws -> FrameRecord {
        try database.video.insertFrame(
            FrameRecord(
                capturedAt: start + Double(milliseconds) / 1_000,
                displayID: 1,
                videoSegmentID: segmentID,
                offsetMilliseconds: milliseconds,
                momentRowID: try database.moments.rowID(for: moment.id)
            )
        )
    }
    let beside = try add(1_000, showing: notes)
    _ = try add(1_002, showing: vault)
    let alone = try add(10_000, showing: notes)

    let shared = database.hiding(ShareFilter(bundleIDs: ["com.example.Vault"])).video

    #expect(try shared.isUniqueFrame(alone))
    #expect(try !shared.isUniqueFrame(beside))
}

@Test func aRowThatEndsBeforeItStartsIsHiddenOnceARuleExists() throws {
    let database = try TempDatabase().openDatabase()
    var backwards = makeMoment("ledger backwards", title: "Backwards")
    backwards.updatedAt = backwards.timestamp - 1
    try database.moments.insert(backwards)
    try database.moments.insert(makeMoment("ledger forwards", title: "Forwards"))

    let shared = database.hiding(ShareFilter(bundleIDs: ["com.example.Other"])).moments

    #expect(try database.moments.search("ledger").count == 2)
    #expect(try shared.search("ledger").map(\.moment.windowTitle) == ["Forwards"])
}

@Test func databaseCopiesThatCannotBeListedAreReported() {
    let missing = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-storage-no-folder-\(UUID().uuidString)")

    let result = DatabaseUpgrade.removeAllBackups(in: missing)

    #expect(result.removed.isEmpty)
    #expect(result.errors.count == 1)
}
