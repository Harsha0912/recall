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

    #expect(!server.isEnabled)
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

    #expect(server.isEnabled)
    #expect(line.hasPrefix("listening on 127.0.0.1:"))
    #expect(await server.statusLine() == "stopped")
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

    #expect(server.isEnabled)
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
