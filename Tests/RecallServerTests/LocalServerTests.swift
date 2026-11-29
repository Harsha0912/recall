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

    #expect(await server.statusLine().hasPrefix("off"))
    let tokenFile = ServerToken(dataDirectory: context.dataDirectory).fileURL
    #expect(!FileManager.default.fileExists(atPath: tokenFile.path))
}

@Test func anEnabledServerListensAndReportsItsPort() async throws {
    // Port 0 asks macOS for any free port, so the test never collides.
    let context = try context(server: ServerSettings(enabled: true, port: 0))
    defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
    let server = LocalServer(
        context: context,
        control: RecordingControl(dataDirectory: context.dataDirectory)
    )

    try await server.start()
    let line = await server.statusLine()
    await server.stop()

    #expect(line.hasPrefix("listening on 127.0.0.1:"))
    #expect(await server.statusLine() == "stopped")
}
