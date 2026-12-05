import Foundation
import Testing

@testable import RecallStorage

private let copies = 4
private let racingKeyStore = ["RECALL_TEST_KEY_PAUSE": "0.3", "RECALL_TEST_KEY_OVERWRITE": "1"]

@Suite(.serialized) struct ProcessRaceTests {}

extension ProcessRaceTests {
    @Test func processesRacingToMakeTheMediaKeyCanAllReadEachOthersFiles() async throws {
        let root = try makeTemporaryFolder("media-key-race")
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appendingPathComponent("data")
        let keys = try makeKeysFolder(in: root)
        let race = ProcessRace(dataDirectory: data, keysFolder: keys, environment: racingKeyStore)

        let outputs = try await onGCDThread { try race.run("open-media", copies: copies) }

        #expect(outputs == Array(repeating: "ok", count: copies))
        let key = try Data(contentsOf: keys.appendingPathComponent(KeyName.media.rawValue))
        let files = try EncryptedFileStore(
            dataDirectory: data,
            key: key,
            playbackFolder: data.appendingPathComponent("playback")
        )
        let paths = mediaFiles(in: data)
        #expect(paths.count == copies)
        for path in paths {
            #expect(throws: Never.self) { try files.read(path) }
        }
    }

    @Test func processesRacingToCreateTheDatabaseAllWriteWithTheSavedKey() async throws {
        let root = try makeTemporaryFolder("database-key-race")
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appendingPathComponent("data")
        let keys = try makeKeysFolder(in: root)
        let race = ProcessRace(dataDirectory: data, keysFolder: keys, environment: racingKeyStore)

        let outputs = try await onGCDThread { try race.run("open-database", copies: copies) }

        #expect(outputs == Array(repeating: "ok", count: copies))
        let key = try Data(contentsOf: keys.appendingPathComponent(KeyName.database.rawValue))
        let database = try RecallDatabase(
            databaseURL: data.appendingPathComponent(RecallDatabase.fileName),
            keyStore: InMemoryKeyStore(key: key)
        )
        #expect(try database.moments.count() == copies)
    }
}

func makeKeysFolder(in root: URL) throws -> URL {
    let keys = root.appendingPathComponent("keys")
    try FileManager.default.createDirectory(at: keys, withIntermediateDirectories: true)
    return keys
}

func mediaFiles(in data: URL) -> [String] {
    let root = data.appendingPathComponent(MediaFolder.folderName)
    let walker = FileManager.default.enumerator(atPath: root.path)
    var paths: [String] = []
    while let path = walker?.nextObject() as? String {
        if path.hasSuffix(".enc"), !(path as NSString).lastPathComponent.hasPrefix(".") {
            paths.append("\(MediaFolder.folderName)/\(path)")
        }
    }
    return paths
}
