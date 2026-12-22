import Foundation
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private let drive = ProcessInfo.processInfo.environment["RECALL_TEST_EXFAT"]

private func exFATFolder() throws -> URL {
    let disk = try #require(drive)
    var info = statfs()
    try #require(statfs(disk, &info) == 0)
    let kind = withUnsafeBytes(of: info.f_fstypename) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }
    try #require(kind == "exfat")
    return URL(fileURLWithPath: disk).appendingPathComponent("server-\(UUID().uuidString)")
}

@Test(.enabled(if: drive != nil))
func videoIsSavedAndShownFromAnExFATDrive() async throws {
    let folder = try exFATFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let store = try EncryptedFileStore(dataDirectory: folder, key: DatabaseKey.random())
    let media = LazyMediaFiles { store }
    let start = Date().addingTimeInterval(-300)
    await SyntheticVideo.record(
        database: database,
        mediaFiles: media,
        dataDirectory: folder,
        start: start
    )
    let frames = try database.video.frames(from: start.addingTimeInterval(-1), to: Date())
    #expect(frames.count == 4)
    let segment = try #require(
        try database.video.segments(from: start.addingTimeInterval(-1), to: Date()).first
    )
    #expect(try !store.read(segment.file).isEmpty)
    let queries = RecallQueries(
        database: database,
        searcher: KeywordSearch(database: database),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder,
        mediaFiles: media
    )
    let id = try #require(frames.first?.id)
    #expect(try await !queries.frameImage(QueryParameters(["id": "\(id)"])).jpeg.isEmpty)
}

@Test(.enabled(if: drive != nil))
func theLocalServerStartsOnAnExFATDrive() async throws {
    let folder = try exFATFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let server = HTTPServer(
        queries: RecallQueries(
            database: database,
            searcher: KeywordSearch(database: database),
            control: RecordingControl(dataDirectory: folder),
            dataDirectory: folder
        ),
        dataDirectory: folder,
        claudeHidden: ShareFilter()
    )
    _ = try await server.start(port: 0)
    server.stop()
    let token = ServerToken(dataDirectory: folder)
    let first = try #require(try token.read())
    #expect(try token.loadOrCreate() == first)
    #expect(try token.rotate() != first)
}
