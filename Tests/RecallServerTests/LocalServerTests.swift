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

private final class RetryGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<Void, Never>?
    private var opened = false
    private(set) var waits = 0

    func wait() async {
        await withCheckedContinuation { continuation in
            let now = lock.withLock { () -> Bool in
                waits += 1
                if opened { return true }
                waiting = continuation
                return false
            }
            if now { continuation.resume() }
        }
    }

    func open() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            opened = true
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume()
    }
}

@Test func aServerWhosePortIsTakenAfterWakeKeepsRetryingUntilItIsFree() async throws {
    let first = try context(server: ServerSettings(enabled: true, port: 0))
    defer { try? FileManager.default.removeItem(at: first.dataDirectory) }
    let holder = LocalServer(
        context: first,
        control: RecordingControl(dataDirectory: first.dataDirectory)
    )
    try await holder.start()
    let line = await holder.statusLine()
    let port = try #require(Int(line.split(separator: ":").last ?? ""))

    let second = try context(server: ServerSettings(enabled: true, port: port))
    defer { try? FileManager.default.removeItem(at: second.dataDirectory) }
    let gate = RetryGate()
    let server = LocalServer(
        context: second,
        control: RecordingControl(dataDirectory: second.dataDirectory),
        retryWait: { _ in await gate.wait() }
    )
    try await server.start()
    #expect(await server.statusLine().hasSuffix("trying again in 2 s"))

    await holder.stop()
    gate.open()
    let deadline = Date().addingTimeInterval(30)
    while await !server.statusLine().hasPrefix("listening"), Date() < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }

    #expect(await server.statusLine() == "listening on 127.0.0.1:\(port)")
    await server.stop()
    #expect(LocalServer.retryDelay(afterFailures: 1) == 2)
    #expect(LocalServer.retryDelay(afterFailures: 4) == 16)
    #expect(LocalServer.retryDelay(afterFailures: 20) == 60)
}

@Test func stoppingTheServerWhileItIsStillStartingLeavesNoPortBound() async throws {
    let context = try context(server: ServerSettings(enabled: true, port: 0))
    defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
    let gate = RetryGate()
    let (entered, enter) = AsyncStream.makeStream(of: Void.self)
    let server = LocalServer(
        context: context,
        control: RecordingControl(dataDirectory: context.dataDirectory),
        beforeListening: {
            enter.yield()
            await gate.wait()
        }
    )

    let starting = Task { try await server.start() }
    for await _ in entered { break }
    await server.stop()
    gate.open()
    try await starting.value

    #expect(await server.statusLine() == "stopped")
    #expect(try await server.searchPageURL() == nil)
}
