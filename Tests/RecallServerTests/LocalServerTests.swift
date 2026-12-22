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
    let status = await server.statusLine()
    #expect(status.hasPrefix("off"))
    #expect(status.contains("recall server on"))
    #expect(status.contains("Settings… > Developer > Local Server"))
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
    #expect(await server.isEnabled)
    #expect(try await server.searchPageURL() == nil)

    await holder.stop()
    gate.open()
    let deadline = Date().addingTimeInterval(30)
    while await !server.statusLine().hasPrefix("listening"), Date() < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }

    #expect(await server.statusLine() == "listening on 127.0.0.1:\(port)")
    let url = try #require(try await server.searchPageURL())
    await server.stop()
    #expect(url.absoluteString.hasPrefix("http://127.0.0.1:\(port)/ui/#ticket="))
    #expect(try await server.searchPageURL() == nil)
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

private final class FirstCallGate: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private let gate = RetryGate()
    private let (entered, enter) = AsyncStream.makeStream(of: Void.self)

    func pass() async {
        let first = lock.withLock { () -> Bool in
            calls += 1
            return calls == 1
        }
        guard first else { return }
        enter.yield()
        await gate.wait()
    }

    func waitUntilEntered() async {
        for await _ in entered { break }
    }

    func open() { gate.open() }
}

private func takenPort() async throws -> (holder: LocalServer, port: Int, folder: URL) {
    let first = try context(server: ServerSettings(enabled: true, port: 0))
    let holder = LocalServer(
        context: first,
        control: RecordingControl(dataDirectory: first.dataDirectory)
    )
    try await holder.start()
    let line = await holder.statusLine()
    let port = try #require(Int(line.split(separator: ":").last ?? ""))
    return (holder, port, first.dataDirectory)
}

@Test func turningTheServerOffWhileItIsBindingLeavesItOffWithNoRetry() async throws {
    let taken = try await takenPort()
    defer { try? FileManager.default.removeItem(at: taken.folder) }
    let second = try context(server: ServerSettings(enabled: true, port: taken.port))
    defer { try? FileManager.default.removeItem(at: second.dataDirectory) }
    let retries = RetryGate()
    let binding = FirstCallGate()
    let server = LocalServer(
        context: second,
        control: RecordingControl(dataDirectory: second.dataDirectory),
        retryWait: { _ in await retries.wait() },
        beforeListening: { await binding.pass() }
    )

    let starting = Task { try await server.start() }
    await binding.waitUntilEntered()
    try await server.setEnabled(false)
    binding.open()
    try await starting.value

    #expect(await server.statusLine().hasPrefix("off"))
    #expect(retries.waits == 0)
    await taken.holder.stop()
}

@Test func startingAgainWhileAnOlderBindIsPendingLeavesOneRetryLoop() async throws {
    let taken = try await takenPort()
    defer { try? FileManager.default.removeItem(at: taken.folder) }
    let second = try context(server: ServerSettings(enabled: true, port: taken.port))
    defer { try? FileManager.default.removeItem(at: second.dataDirectory) }
    let retries = RetryGate()
    let binding = FirstCallGate()
    let server = LocalServer(
        context: second,
        control: RecordingControl(dataDirectory: second.dataDirectory),
        retryWait: { _ in await retries.wait() },
        beforeListening: { await binding.pass() }
    )

    let older = Task { try await server.start() }
    await binding.waitUntilEntered()
    let newer = Task { try await server.start() }
    try await Task.sleep(for: .milliseconds(50))
    binding.open()
    try await older.value
    try await newer.value
    try await Task.sleep(for: .milliseconds(100))

    #expect(await server.statusLine().hasSuffix("trying again in 2 s"))
    #expect(retries.waits == 1)
    await server.stop()
    await taken.holder.stop()
}

@Test func turningTheServerOnFromTheMenuFailsAtOnceWhenThePortIsTaken() async throws {
    let first = try context(server: ServerSettings(enabled: true, port: 0))
    defer { try? FileManager.default.removeItem(at: first.dataDirectory) }
    let holder = LocalServer(
        context: first,
        control: RecordingControl(dataDirectory: first.dataDirectory)
    )
    try await holder.start()
    let line = await holder.statusLine()
    let port = try #require(Int(line.split(separator: ":").last ?? ""))

    let second = try context(server: ServerSettings(port: port))
    defer { try? FileManager.default.removeItem(at: second.dataDirectory) }
    let gate = RetryGate()
    let server = LocalServer(
        context: second,
        control: RecordingControl(dataDirectory: second.dataDirectory),
        retryWait: { _ in await gate.wait() }
    )
    await #expect(throws: ServerStartError.self) { try await server.setEnabled(true) }

    #expect(await server.isEnabled)
    #expect(await server.statusLine().hasPrefix("could not start"))
    #expect(try await server.searchPageURL() == nil)
    #expect(gate.waits == 0)

    try await server.setEnabled(false)
    await holder.stop()
    try await turnOnOnceThePortIsFree(server)
    #expect(await server.statusLine() == "listening on 127.0.0.1:\(port)")
    await server.stop()
}

private func turnOnOnceThePortIsFree(_ server: LocalServer) async throws {
    for _ in 0..<50 {
        do {
            try await server.setEnabled(true)
            return
        } catch is ServerStartError {
            try await server.setEnabled(false)
            try await Task.sleep(for: .milliseconds(100))
        }
    }
    try await server.setEnabled(true)
}

@Test func discardingBuffersOrStoppingTheServerDeletesTheIdleDecryptedSegment() async throws {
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
        request.timeoutInterval = 300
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
    await LiveSources(sources: [server]).discardBuffered()
    #expect(plaintextFiles().isEmpty)

    #expect(try await fetchFrame() == 200)
    #expect(plaintextFiles().count == 1)
    await server.stop()
    #expect(plaintextFiles().isEmpty)
}
