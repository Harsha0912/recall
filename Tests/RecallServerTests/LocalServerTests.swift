import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallServer

private func context(server: ServerSettings) throws -> CaptureContext {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-local-server-tests-\(UUID().uuidString)")
    return CaptureContext(
        config: RecallConfig(dataDirectory: folder, server: server),
        hardware: .heavy,
        database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()),
        mediaFiles: LazyMediaFiles { throw CocoaError(.featureUnsupported) }
    )
}

@Test func theServerStaysOffUnlessConfigTurnsItOn() async throws {
    let context = try context(server: ServerSettings())
    defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
    let server = LocalServer(
        context: context,
        control: RecordingControl(dataDirectory: context.dataDirectory)
    )

    try await server.start()

    #expect(await !server.isEnabled)
    #expect(await server.statusLine().hasPrefix("off"))
    let tokenFile = ServerToken(dataDirectory: context.dataDirectory).fileURL
    #expect(!FileManager.default.fileExists(atPath: tokenFile.path))
}

@Test func anEnabledServerListensAndReportsItsPort() async throws {
    let context = try context(server: ServerSettings(enabled: true, port: 0))
    defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
    let server = LocalServer(
        context: context,
        control: RecordingControl(dataDirectory: context.dataDirectory)
    )

    try await server.start()
    let line = await server.statusLine()
    await server.stop()

    #expect(await server.isEnabled)
    #expect(line.hasPrefix("listening on 127.0.0.1:"))
    #expect(await server.statusLine() == "stopped")
}

@Test func theMenuSwitchStartsAndStopsTheServerWithoutARestart() async throws {
    let context = try context(server: ServerSettings(port: 0))
    defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
    let server = LocalServer(
        context: context,
        control: RecordingControl(dataDirectory: context.dataDirectory)
    )
    try await server.start()
    #expect(try await server.searchPageURL() == nil)

    try await server.setEnabled(true)
    #expect(await server.isEnabled)
    #expect(await server.statusLine().hasPrefix("listening on 127.0.0.1:"))
    #expect(try await server.searchPageURL() != nil)

    try await server.setEnabled(false)
    #expect(await !server.isEnabled)
    #expect(await server.statusLine().hasPrefix("off"))
    #expect(try await server.searchPageURL() == nil)
}

@Test func aServerThatCannotBindIsEnabledButHasNoSearchPageUntilItStarts() async throws {
    let first = try context(server: ServerSettings(enabled: true, port: 0))
    defer { try? FileManager.default.removeItem(at: first.dataDirectory) }
    let holder = LocalServer(
        context: first,
        control: RecordingControl(dataDirectory: first.dataDirectory)
    )
    try await holder.start()
    let line = await holder.statusLine()
    let port = try #require(line.split(separator: ":").last.flatMap { Int($0) })

    let second = try context(server: ServerSettings(enabled: true, port: port))
    defer { try? FileManager.default.removeItem(at: second.dataDirectory) }
    let server = LocalServer(
        context: second,
        control: RecordingControl(dataDirectory: second.dataDirectory)
    )
    await #expect(throws: ServerStartError.self) { try await server.start() }

    #expect(await server.isEnabled)
    #expect(try await server.searchPageURL() == nil)

    await holder.stop()
    try await startOnceThePortIsFree(server)
    let url = try #require(try await server.searchPageURL())
    await server.stop()

    #expect(url.absoluteString.hasPrefix("http://127.0.0.1:\(port)/ui/#ticket="))
    #expect(try await server.searchPageURL() == nil)
}

private func startOnceThePortIsFree(_ server: LocalServer) async throws {
    for _ in 0..<50 {
        do {
            try await server.start()
            return
        } catch is ServerStartError {
            try await Task.sleep(for: .milliseconds(100))
        }
    }
    try await server.start()
}

@Test func stoppingTheServerDeletesTheDecryptedSegmentBeforeItReturns() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-local-server-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let key = DatabaseKey.random()
    let playback = folder.appendingPathComponent("playback")
    let mediaFiles = LazyMediaFiles {
        try EncryptedFileStore(dataDirectory: folder, key: key, playbackFolder: playback)
    }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let start = Date().addingTimeInterval(-600)
    await SyntheticVideo.record(
        database: database,
        mediaFiles: mediaFiles,
        dataDirectory: folder,
        start: start
    )
    let server = LocalServer(
        context: CaptureContext(
            config: RecallConfig(
                dataDirectory: folder,
                server: ServerSettings(enabled: true, port: 0)
            ),
            hardware: .heavy,
            database: database,
            mediaFiles: mediaFiles
        ),
        control: RecordingControl(dataDirectory: folder)
    )
    try await server.start()
    let line = await server.statusLine()
    let port = try #require(line.split(separator: ":").last.flatMap { Int($0) })
    let token = try ServerToken(dataDirectory: folder).loadOrCreate()
    func fetchFrame() async throws -> Int {
        let at = ISO8601DateFormatter().string(from: start.addingTimeInterval(0.4))
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/v1/frame?at=\(at)"))
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }
    func plaintextFiles() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: playback.path)) ?? []
        return names.filter { $0.hasSuffix(".mp4") }
    }

    #expect(try await fetchFrame() == 200)
    #expect(plaintextFiles().count == 1)
    await server.clearFrameCache()
    #expect(plaintextFiles().isEmpty)

    #expect(try await fetchFrame() == 200)
    #expect(plaintextFiles().count == 1)
    await server.stop()
    #expect(plaintextFiles().isEmpty)
}
