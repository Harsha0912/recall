import Foundation
import Testing

@testable import RecallStorage

private func makeStore(chunkSize: Int = 16, key: Data = DatabaseKey.random()) throws
    -> EncryptedFileStore
{
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-media-tests-\(UUID().uuidString)")
    return try EncryptedFileStore(
        dataDirectory: folder,
        key: key,
        chunkSize: chunkSize,
        playbackFolder: folder.appendingPathComponent("playback")
    )
}

private let sample = Data("The quarterly budget review moved to Friday at noon.".utf8)
private let day = Date(timeIntervalSince1970: 1_800_000_000)

private func permissions(of url: URL) throws -> Int {
    let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
    return (mode as? NSNumber)?.intValue ?? -1
}

private func tamper(_ store: EncryptedFileStore, _ path: String, _ change: (inout Data) -> Void)
    throws
{
    let url = try store.folder.url(for: path)
    var bytes = try Data(contentsOf: url)
    change(&bytes)
    try bytes.write(to: url)
}

@Test(arguments: [0, 5, 16, 52])
func roundTripsSmallAndMultiChunkData(length: Int) throws {
    let store = try makeStore()
    let plain = Data(sample.prefix(length))

    let path = try store.write(plain, kind: .audio, startedAt: day, fileExtension: "m4a")

    #expect(try store.read(path) == plain)
    var chunks: [Data] = []
    try store.forEachChunk(of: path) { chunks.append($0) }
    #expect(chunks.reduce(Data(), +) == plain)
    #expect(chunks.count == max(1, (length + 15) / 16))
}

@Test func writesFromAPlainFileIntoAPrivateDayFolder() throws {
    let store = try makeStore(chunkSize: 1_000)
    let plainURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-plain-\(UUID().uuidString).mov")
    let big = Data((0..<10_500).map { UInt8($0 % 251) })
    try big.write(to: plainURL)
    defer { try? FileManager.default.removeItem(at: plainURL) }

    let path = try store.write(
        contentsOf: plainURL,
        kind: .video,
        startedAt: day,
        fileExtension: "mov"
    )

    #expect(path.hasPrefix("media/video/"))
    #expect(path.hasSuffix(".mov.enc"))
    let url = try store.folder.url(for: path)
    #expect(try permissions(of: url) == 0o600)
    #expect(try permissions(of: url.deletingLastPathComponent()) == 0o700)
    #expect(try permissions(of: store.folder.root) == 0o700)
    #expect(try store.read(path) == big)
}

@Test func concurrentMediaWritesPublishOneCompleteFileAndLeaveNoPartials() async throws {
    let store = try makeStore(chunkSize: 1_024)
    defer { try? FileManager.default.removeItem(at: store.folder.dataDirectory) }
    let path = "media/audio/shared.m4a.enc"
    let published = try await withThrowingTaskGroup(of: Data?.self) { group in
        for byte in UInt8(0)..<6 {
            group.addTask {
                let data = Data(repeating: byte, count: 32_768)
                do {
                    try store.write(data, at: path)
                    return data
                } catch CocoaError.fileWriteFileExists {
                    return nil
                }
            }
        }
        var winners: [Data] = []
        for try await result in group {
            if let result { winners.append(result) }
        }
        return winners
    }

    #expect(published.count == 1)
    #expect(try store.read(path) == published.first)
    let url = try store.folder.url(for: path)
    let names = try FileManager.default.contentsOfDirectory(
        atPath: url.deletingLastPathComponent().path
    )
    #expect(names == [url.lastPathComponent])
}

@Test func privateFileCreationRefusesAnExistingFile() throws {
    let store = try makeStore()
    defer { try? FileManager.default.removeItem(at: store.folder.dataDirectory) }
    let url = try store.folder.url(for: "media/audio/occupied")
    try store.folder.createFolders(for: url)
    try sample.write(to: url)

    #expect(throws: POSIXError.self) {
        _ = try EncryptedFileStore.createPrivateFile(at: url)
    }
    #expect(try Data(contentsOf: url) == sample)
}

@Test func ciphertextDoesNotContainThePlaintext() throws {
    let store = try makeStore(chunkSize: 1_024)
    let path = try store.write(sample, kind: .audio, startedAt: day, fileExtension: "m4a")

    let onDisk = try Data(contentsOf: store.folder.url(for: path))

    #expect(onDisk.range(of: Data("budget".utf8)) == nil)
    #expect(onDisk.range(of: sample) == nil)
}

@Test func theWrongKeyFails() throws {
    let store = try makeStore()
    let path = try store.write(sample, kind: .audio, startedAt: day, fileExtension: "m4a")
    let other = try EncryptedFileStore(
        dataDirectory: store.folder.dataDirectory,
        key: DatabaseKey.random(),
        chunkSize: 16
    )

    #expect(throws: EncryptedFileError.damaged) { try other.read(path) }
}

@Test func aFlippedByteFails() throws {
    let store = try makeStore()
    let path = try store.write(sample, kind: .audio, startedAt: day, fileExtension: "m4a")

    try tamper(store, path) { $0[$0.count / 2] ^= 0x01 }

    #expect(throws: EncryptedFileError.damaged) { try store.read(path) }
}

@Test func aTruncatedFileFails() throws {
    let store = try makeStore()
    let path = try store.write(sample, kind: .audio, startedAt: day, fileExtension: "m4a")
    let record = 16 + EncryptedFileFormat.nonceSize + EncryptedFileFormat.tagSize

    try tamper(store, path) { $0 = $0.prefix(EncryptedFileFormat.headerSize + record) }
    #expect(throws: EncryptedFileError.damaged) { try store.read(path) }

    try tamper(store, path) { $0 = $0.prefix(EncryptedFileFormat.headerSize + 10) }
    #expect(throws: EncryptedFileError.truncated) { try store.read(path) }
}

@Test func swappedChunksFail() throws {
    let store = try makeStore()
    let path = try store.write(sample, kind: .audio, startedAt: day, fileExtension: "m4a")
    let header = EncryptedFileFormat.headerSize
    let record = 16 + EncryptedFileFormat.nonceSize + EncryptedFileFormat.tagSize

    try tamper(store, path) { bytes in
        let first = bytes.subdata(in: header..<header + record)
        let second = bytes.subdata(in: header + record..<header + 2 * record)
        bytes.replaceSubrange(header..<header + 2 * record, with: second + first)
    }

    #expect(throws: EncryptedFileError.damaged) { try store.read(path) }
}

@Test func decryptsToAPrivateTemporaryFileForPlayback() throws {
    let store = try makeStore()
    let path = try store.write(sample, kind: .video, startedAt: day, fileExtension: "mov")

    let playback = try store.decryptToTemporaryFile(path)
    defer { try? FileManager.default.removeItem(at: playback) }

    #expect(playback.pathExtension == "mov")
    #expect(try Data(contentsOf: playback) == sample)
    #expect(try permissions(of: playback) == 0o600)
}

@Test func playbackRemovesCopiesOfEndedProcessesAndKeepsThoseStillPlaying() throws {
    let store = try makeStore()
    defer { try? FileManager.default.removeItem(at: store.folder.dataDirectory) }
    let path = try store.write(sample, kind: .video, startedAt: day, fileExtension: "mov")
    let playing = try store.decryptToTemporaryFile(path)
    let other = store.playbackFolder.appendingPathComponent("\(getppid())_\(UUID().uuidString).mov")
    let ended = store.playbackFolder.appendingPathComponent("\(pid_t.max)_\(UUID().uuidString).mov")
    try sample.write(to: other)
    try sample.write(to: ended)

    let next = try store.decryptToTemporaryFile(path)

    #expect(!FileManager.default.fileExists(atPath: ended.path))
    #expect(try Data(contentsOf: playing) == sample)
    #expect(try Data(contentsOf: other) == sample)
    #expect(try Data(contentsOf: next) == sample)
    #expect(next != playing)
}

@Test func deleteRemovesTheFileAndRefusesPathsOutsideMedia() throws {
    let store = try makeStore()
    let path = try store.write(sample, kind: .audio, startedAt: day, fileExtension: "m4a")

    let invalid = path + "\0suffix"
    #expect(throws: EncryptedFileError.invalidPath(invalid)) { try store.delete(invalid) }
    #expect(try store.read(path) == sample)

    try store.delete(path)
    try store.delete(path)

    #expect(!FileManager.default.fileExists(atPath: try store.folder.url(for: path).path))
    #expect(throws: EncryptedFileError.invalidPath("media/../recall.db")) {
        try store.delete("media/../recall.db")
    }
    #expect(throws: EncryptedFileError.invalidPath("/etc/hosts")) { try store.read("/etc/hosts") }
}

@Test func openRefusesToMakeANewKeyForExistingFiles() throws {
    let keys = InMemoryKeyStore()
    let first = try makeStore()
    let folder = first.folder.dataDirectory
    let opened = try EncryptedFileStore.open(in: folder, keyStore: keys)
    _ = try opened.write(sample, kind: .audio, startedAt: day, fileExtension: "m4a")

    #expect(try keys.readKey(named: .media) != nil)
    #expect(throws: EncryptedFileError.self) {
        try EncryptedFileStore.open(in: folder, keyStore: InMemoryKeyStore())
    }
}

@Test func abandonedPlaybackCleanupLeavesOtherFilesAndDirectoriesAlone() throws {
    let store = try makeStore()
    let manager = FileManager.default
    defer { try? manager.removeItem(at: store.folder.dataDirectory) }
    let folder = store.playbackFolder
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    func candidate() -> URL {
        folder.appendingPathComponent("\(pid_t.max)_\(UUID().uuidString).mov")
    }
    let other = folder.appendingPathComponent("\(pid_t.max)_notes.txt")
    let system = folder.appendingPathComponent("1_\(UUID().uuidString).mov")
    let ownedDirectory = candidate()
    let nested = ownedDirectory.appendingPathComponent("important")
    let link = candidate()
    let secondLink = candidate()
    try manager.createDirectory(at: ownedDirectory, withIntermediateDirectories: false)
    for url in [other, system, nested] {
        try sample.write(to: url)
    }
    try manager.createSymbolicLink(at: link, withDestinationURL: other)
    try manager.linkItem(at: other, to: secondLink)

    let result = EncryptedFileStore.removeAbandonedPlayback(in: folder)

    #expect(result.removed == 0)
    #expect(result.errors.isEmpty)
    for url in [other, system, nested, link, secondLink] {
        #expect(try Data(contentsOf: url) == sample)
    }
}
