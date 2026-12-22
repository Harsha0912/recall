import Foundation
import Network
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallServer

private func part(_ label: String, of value: Any) -> Any? {
    Mirror(reflecting: value).children.first { $0.label == label }?.value
}

private func failureReport(of server: LocalServer) throws -> @Sendable (NWListener.State) -> Void {
    let http = try #require(part("server", of: server) as? HTTPServer)
    let locked = try #require(part("listener", of: http) as? LockedListener)
    let active = try #require(locked.current)
    let listener = try #require(part("listener", of: active.http) as? NWListener)
    return try #require(listener.stateUpdateHandler)
}

private let networkDown = NWListener.State.failed(.posix(.ENETDOWN))

private final class HandClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = ContinuousClock.now

    var now: ContinuousClock.Instant { lock.withLock { time } }

    func advance(_ duration: Duration) { lock.withLock { time += duration } }
}

private actor Waits {
    private(set) var asked: [TimeInterval] = []
    private var held: [CheckedContinuation<Void, Never>] = []

    func wait(_ seconds: TimeInterval) async {
        asked.append(seconds)
        await withCheckedContinuation { held.append($0) }
    }

    func release() {
        held.forEach { $0.resume() }
        held = []
    }

    func releaseNext() async throws {
        let deadline = Date().addingTimeInterval(30)
        while held.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!held.isEmpty)
        release()
    }
}

private struct Stage {
    let folder: URL
    let server: LocalServer
    let waits = Waits()
    let clock = HandClock()

    init(enabled: Bool = true, port: UInt16 = 0) throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-listener-tests-\(UUID().uuidString)")
        server = LocalServer(
            context: CaptureContext(
                config: RecallConfig(
                    dataDirectory: folder,
                    server: ServerSettings(enabled: enabled, port: Int(port))
                ),
                hardware: .heavy,
                database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()),
                mediaFiles: LazyMediaFiles { throw CocoaError(.featureUnsupported) }
            ),
            control: RecordingControl(dataDirectory: folder),
            retryWait: { [waits] in await waits.wait($0) },
            now: { [clock] in clock.now }
        )
    }

    func status(startsWith start: String) async throws -> String {
        let deadline = Date().addingTimeInterval(30)
        while await !server.statusLine().hasPrefix(start), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        return await server.statusLine()
    }

    func port() async throws -> UInt16 {
        let line = try await status(startsWith: "listening on ")
        return try #require(line.split(separator: ":").last.flatMap { UInt16($0) })
    }

    func breakListener() async throws {
        _ = try await port()
        try failureReport(of: server)(networkDown)
    }

    func reopened() async throws {
        let deadline = Date().addingTimeInterval(30)
        while await !server.statusLine().hasPrefix("listening on "), Date() < deadline {
            await waits.release()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await server.statusLine().hasPrefix("listening on "))
    }

    func end() async {
        await server.stop()
        await waits.release()
        try? FileManager.default.removeItem(at: folder)
    }
}

private func answers(_ port: UInt16) async -> Bool {
    guard let url = URL(string: "http://127.0.0.1:\(port)/v1/status") else { return false }
    let session = URLSession(configuration: .ephemeral)
    return (try? await session.data(from: url)) != nil
}

@Suite(.serialized) struct ListenerRecoveryTests {
    @Test func aListenerThatFailsWhileRunningSaysSoAndComesBack() async throws {
        let stage = try Stage()
        try await stage.server.start()
        #expect(await answers(try stage.port()))

        try await stage.breakListener()
        let line = try await stage.status(startsWith: "stopped listening on port ")
        #expect(line.hasPrefix("stopped listening on port "))
        #expect(line.hasSuffix(", trying again in 2 s"))
        #expect(try await stage.server.searchPageURL() == nil)

        try await stage.waits.releaseNext()
        #expect(await answers(try stage.port()))
        #expect(try await stage.server.searchPageURL() != nil)
        await stage.end()
    }

    @Test func aListenerThatKeepsFailingIsReopenedMoreAndMoreRarely() async throws {
        let stage = try Stage()
        try await stage.server.start()

        for _ in 0..<3 {
            try await stage.breakListener()
            _ = try await stage.status(startsWith: "stopped listening on port ")
            try await stage.waits.releaseNext()
        }
        _ = try await stage.port()
        stage.clock.advance(.seconds(LocalServer.longestRetry))
        try await stage.breakListener()
        _ = try await stage.status(startsWith: "stopped listening on port ")

        try await stage.waits.releaseNext()
        #expect(await stage.waits.asked == [2, 4, 8, 2])
        await stage.end()
    }

    @Test(arguments: [true, false])
    func stoppingOrTurningOffAfterAFailureOpensNothing(turnsOff: Bool) async throws {
        let stage = try Stage()
        try await stage.server.start()
        try await stage.breakListener()
        _ = try await stage.status(startsWith: "stopped listening on port ")

        if turnsOff {
            try await stage.server.setEnabled(false)
        } else {
            await stage.server.stop()
        }
        try await stage.waits.releaseNext()
        try await Task.sleep(for: .milliseconds(300))
        #expect(await stage.server.statusLine().hasPrefix(turnsOff ? "off" : "stopped"))
        #expect(await !stage.server.statusLine().hasPrefix("stopped listening"))
        #expect(try await stage.server.searchPageURL() == nil)
        await stage.end()
    }

    @Test func aServerTurnedOnFromTheMenuAlsoComesBack() async throws {
        let stage = try Stage(enabled: false)
        try await stage.server.setEnabled(true)
        try await stage.breakListener()
        _ = try await stage.status(startsWith: "stopped listening on port ")
        try await stage.waits.releaseNext()
        #expect(await answers(try stage.port()))
        await stage.end()
    }

    @Test func theServerComesBackOnTheSamePort() async throws {
        let first = try Stage()
        try await first.server.start()
        let port = try await first.port()
        await first.end()

        let stage = try Stage(port: port)
        try await stage.server.start()
        try await stage.reopened()
        #expect(await answers(port))
        try await stage.breakListener()
        _ = try await stage.status(startsWith: "stopped listening on port \(port) ")
        try await stage.reopened()
        #expect(await stage.server.statusLine() == "listening on 127.0.0.1:\(port)")
        #expect(await answers(port))
        await stage.end()
    }

    @Test func aFailureCountsOnlyForTheCurrentListener() {
        let state = LockedListener()
        let page = SearchPageRoutes(readToken: { nil }, pageToken: { $0 })
        let error = ServerStartError(port: 1, underlying: .posix(.ENETDOWN))
        func install(_ attempt: UUID) -> Bool {
            let http = HTTPListener { _ in HTTPResponse(status: 204) }
            return state.install(http, port: 1, page: page, attempt: attempt)
        }
        let early = state.begin()
        #expect(!state.lose(early, because: error))
        #expect(!install(early))
        #expect(state.loss(of: early) != nil)

        let older = state.begin()
        #expect(install(older))
        let newer = state.begin()
        #expect(install(newer))
        #expect(!state.lose(older, because: error))
        #expect(state.port(for: newer) == 1)
        #expect(state.lose(newer, because: error))
        #expect(!state.lose(newer, because: error))
        #expect(state.current == nil)

        let stopped = state.begin()
        #expect(install(stopped))
        state.stop()
        #expect(!state.lose(stopped, because: error))
    }

    @Test func aLateFailureFromBeforeARestartChangesNothing() async throws {
        let stage = try Stage()
        try await stage.server.start()
        let report = try failureReport(of: stage.server)

        await stage.server.stop()
        report(networkDown)
        #expect(await stage.server.statusLine() == "stopped")

        try await stage.server.start()
        let line = await stage.server.statusLine()
        report(networkDown)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await stage.server.statusLine() == line)
        #expect(await answers(try stage.port()))
        #expect(await stage.waits.asked.isEmpty)
        await stage.end()
    }
}
