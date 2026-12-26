import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private struct DiscardRegressionRig {
    let folder: URL
    let database: RecallDatabase
    let files: EncryptedFileStore
    let path: String
    let row: MediaRow

    init() throws {
        folder = try makeTemporaryFolder("storage-discard-regression")
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        files = try EncryptedFileStore(
            dataDirectory: folder,
            key: DatabaseKey.random(),
            playbackFolder: folder.appendingPathComponent("playback")
        )
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        path = try files.write(
            Data("a movie".utf8),
            kind: .video,
            startedAt: start,
            fileExtension: "mp4"
        )
        let segment = VideoSegment(
            displayID: 1,
            file: path,
            startedAt: start,
            endedAt: start + 5,
            bytes: try EncryptedFileStore.size(of: files.folder.url(for: path)),
            width: 64,
            height: 36
        )
        row = .video(segment, frames: [PendingFrame(capturedAt: start, offsetMilliseconds: 0)])
    }

    var discarded: DiscardedVideo { DiscardedVideo(dataDirectory: folder) }

    func url(_ path: String) throws -> URL { try files.folder.url(for: path) }

    func exists(_ path: String) throws -> Bool {
        FileManager.default.fileExists(atPath: try url(path).path)
    }

    func lock(_ path: String, _ isLocked: Bool) throws {
        try FileManager.default.setAttributes([.immutable: isLocked], ofItemAtPath: url(path).path)
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@Test func aDiscardedMovieThatCannotGoYetIsRememberedUntilItDoes() throws {
    let rig = try DiscardRegressionRig()
    defer { rig.remove() }
    try rig.database.insert(rig.row)
    try rig.lock(rig.path, true)
    defer { try? rig.lock(rig.path, false) }

    #expect(throws: POSIXError.self) { try rig.discarded.remove(rig.path, from: rig.database) }

    #expect(try rig.database.mediaFilePaths().isEmpty)
    #expect(try rig.discarded.files() == [rig.path])
    let refused = rig.discarded.finish(in: rig.database)
    #expect(refused.removed == 0)
    #expect(refused.errors.count == 1)
    #expect(try rig.discarded.files() == [rig.path])

    try rig.lock(rig.path, false)
    #expect(rig.discarded.finish(in: rig.database).removed == 1)
    #expect(try !rig.exists(rig.path))
    #expect(try rig.discarded.files().isEmpty)
}

@Test func aDiscardedMovieGoesEvenWhenItsNoteCannot() throws {
    let rig = try DiscardRegressionRig()
    defer { rig.remove() }
    try PendingMediaRows.keep(rig.row, in: rig.files)
    let note = PendingMediaRows.sidecarPath(for: rig.path)
    try rig.lock(note, true)
    defer { try? rig.lock(note, false) }

    #expect(throws: POSIXError.self) { try rig.discarded.remove(rig.path, from: rig.database) }

    #expect(try !rig.exists(rig.path))
    #expect(try rig.exists(note))
    #expect(try rig.discarded.files() == [rig.path])

    try rig.lock(note, false)
    #expect(rig.discarded.finish(in: rig.database).removed == 1)
    #expect(try !rig.exists(note))
    #expect(try rig.discarded.files().isEmpty)
}
