import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let olderProgram = #"""
    import Foundation
    import RecallCore
    import RecallStorage

    let arguments = CommandLine.arguments
    let folder = URL(fileURLWithPath: arguments[1])
    let keys = FileKeyStore(
        folder: URL(fileURLWithPath: arguments[2]), pauseAfterMissingRead: 0, overwrites: false)
    let day = Date(timeIntervalSince1970: 1_800_000_000)
    func check(_ passed: Bool, _ what: String) {
        guard !passed else { return }
        print("FAILED \(what)")
        exit(1)
    }
    do {
        var database: RecallDatabase? = try RecallDatabase.open(in: folder, keyStore: keys)
        let media = try EncryptedFileStore.open(in: folder, keyStore: keys)
        let count = try database!.moments.count()
        check(count == 40, "count \(count)")
        check(try database!.moments.search("harbor").isEmpty == false, "old text search")
        check(try database!.transcripts.search("lighthouse").count == 4, "old transcript search")
        for index in 0..<20 {
            try database!.moments.insert(
                Moment(
                    timestamp: day.addingTimeInterval(1_000 + Double(index)), appName: "Older",
                    bundleID: "com.example.older", windowTitle: "Older \(index)",
                    text: "Meadow page \(index)", source: .accessibility))
        }
        let start = day.addingTimeInterval(1_000)
        let sound = Data("older sound".utf8)
        let audio = try media.write(sound, kind: .audio, startedAt: start, fileExtension: "m4a")
        let saved = try database!.audioSegments.insert(
            AudioSegment(
                stream: .mic, file: audio, startedAt: start,
                endedAt: start.addingTimeInterval(30), bytes: sound.count))
        _ = try database!.transcripts.insert(
            TranscriptRecord(
                audioSegmentID: saved.id, stream: .mic, startedAt: start,
                endedAt: start.addingTimeInterval(30), speaker: "Speaker 1",
                text: "The older app heard a cuckoo."))
        let video = try media.write(
            Data("older picture".utf8), kind: .video, startedAt: start, fileExtension: "mp4")
        _ = try database!.video.insertSegment(
            VideoSegment(
                displayID: 1, file: video, startedAt: start, endedAt: start.addingTimeInterval(60),
                bytes: 13, width: 100, height: 100))
        let deleted = try database!.deleteRecords(from: day, to: day.addingTimeInterval(5))
        check(deleted.moments == 5, "deleted \(deleted.moments)")
        check(deleted.purged, "purge")
        database = nil
        let again = try RecallDatabase.open(in: folder, keyStore: keys)
        check(try again.moments.count() == 55, "count after reopening")
        check(try again.moments.search("meadow", limit: 50).count == 20, "new text search")
        check(try again.transcripts.search("cuckoo").count == 1, "new transcript search")
        check(try again.schemaVersion() == 10, "schema")
        print("OLDER RECALL OK")
    } catch {
        print("FAILED \(error)")
        exit(1)
    }
    """#

@Suite struct OlderRecallTests {
    @Test(arguments: [
        "9fa100e0c13bd8d33ad6b6d02bf58bfe8c4b23da", "v1.0.0-rc.4",
    ])
    func anOlderBuildSearchesAndSavesInAHistoryWithBackupTables(commit: String) async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: backupDay)
        _ = try old.database.deleteRecords(
            from: backupDay.addingTimeInterval(5_000),
            to: backupDay.addingTimeInterval(5_010)
        )
        let line = try #require(try old.database.recordedLine())
        #expect(line.deletions == 1)
        let keys = old.root.appendingPathComponent("keys", isDirectory: true)
        try FileManager.default.createDirectory(at: keys, withIntermediateDirectories: true)
        for name in [KeyName.database, .media] {
            let key = try #require(try old.keys.readKey(named: name))
            try key.write(to: keys.appendingPathComponent(name.rawValue))
        }

        let source = old.root.appendingPathComponent("source", isDirectory: true)
        try await run(
            "/usr/bin/git",
            [
                "clone", "-q", "https://github.com/Harsha0912/recall.git", source.path,
            ]
        )
        try await run("/usr/bin/git", ["-C", source.path, "checkout", "-q", "--detach", commit])
        let helper = source.appendingPathComponent("Tests/RecallTestHelper/main.swift")
        try Data(olderProgram.utf8).write(to: helper)
        try await run(
            "/usr/bin/xcrun",
            [
                "swift", "build", "--disable-keychain", "--package-path", source.path,
                "--product", "RecallTestHelper",
            ]
        )
        let program = source.appendingPathComponent(".build/debug/RecallTestHelper")
        let said = try await run(program.path, [old.folder.path, keys.path])
        #expect(said.contains("OLDER RECALL OK"))

        let database = try #require(
            try RecallDatabase.openExisting(in: old.folder, keyStore: old.keys)
        )
        #expect(try database.recordedLine() == line)
        #expect(try database.moments.count() == 55)
        #expect(try database.moments.search("meadow", limit: 50).count == 20)
        try RecallDatabase.checkWhole(database.database)
        _ = try await old.backup().run(now: backupDay.addingTimeInterval(60))
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        try expectSame(try new.open(), as: database)
    }
}

@discardableResult
private func run(_ program: String, _ arguments: [String]) async throws -> String {
    let process = Process()
    let log = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    FileManager.default.createFile(atPath: log.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: log) }
    let output = try FileHandle(forWritingTo: log)
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = output
    try await withCheckedThrowingContinuation { (ended: CheckedContinuation<Void, any Error>) in
        process.terminationHandler = { _ in ended.resume() }
        do { try process.run() } catch { ended.resume(throwing: error) }
    }
    let said = String(decoding: try Data(contentsOf: log), as: UTF8.self)
    let tail = String(said.suffix(300)).replacingOccurrences(of: "\n", with: " | ")
    try #require(process.terminationStatus == 0, "\(tail)")
    return said
}
