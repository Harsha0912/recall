import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallServer

private let request = "GET /held HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"

private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var opened = false

    var hasEntered: Bool { lock.withLock { entered } }

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock {
                entered = true
                if opened { return true }
                waiter = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let waiting: CheckedContinuation<Void, Never>? = lock.withLock {
            opened = true
            let current = waiter
            waiter = nil
            return current
        }
        waiting?.resume()
    }
}

private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<200 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

@Test func holdsCountUntilEachEndsOnce() {
    let activity = RequestActivity()
    #expect(!activity.isBusy)
    let first = activity.begin()
    let second = activity.begin()
    #expect(activity.count == 2)
    first.end()
    first.end()
    #expect(activity.count == 1)
    #expect(activity.isBusy)
    second.end()
    #expect(activity.count == 0)
    #expect(!activity.isBusy)
}

@Test func aDroppedHoldStillEnds() {
    let activity = RequestActivity()
    do {
        _ = activity.begin()
    }
    #expect(!activity.isBusy)
}

@Test func concurrentHoldsDrainToIdle() async {
    let activity = RequestActivity()
    await withTaskGroup(of: Void.self) { group in
        for _ in 0..<64 {
            group.addTask {
                let hold = activity.begin()
                await Task.yield()
                hold.end()
            }
        }
    }
    #expect(activity.count == 0)
}

@Test func anIdleConnectionIsNotBusy() async throws {
    let activity = RequestActivity()
    let server = HTTPListener(
        timeouts: HTTPTimeouts(read: 0.4, handler: 5),
        activity: activity
    ) { _ in .json(["ok": true]) }
    let port = try await server.start(port: 0)
    defer { server.stop() }

    let idle = Task { try await RawHTTP.send("GET /held HTTP/1.1\r\n", port: port) }
    try await Task.sleep(for: .milliseconds(100))
    #expect(!server.hasActiveRequests)

    let response = try await idle.value

    #expect(response.hasPrefix("HTTP/1.1 408"))
    #expect(!server.hasActiveRequests)
}

@Test func aRequestIsBusyUntilItsReplyIsSent() async throws {
    let activity = RequestActivity()
    let gate = Gate()
    let server = HTTPListener(activity: activity) { _ in
        await gate.wait()
        return .json(["ok": true])
    }
    let port = try await server.start(port: 0)
    defer { server.stop() }
    #expect(!server.hasActiveRequests)

    let reply = Task { try await RawHTTP.send(request, port: port) }
    #expect(await eventually { gate.hasEntered })
    #expect(server.hasActiveRequests)
    try await Task.sleep(for: .milliseconds(50))
    #expect(server.hasActiveRequests)

    gate.open()
    let response = try await reply.value

    #expect(response.hasPrefix("HTTP/1.1 200"))
    #expect(await eventually { !server.hasActiveRequests })
}

@Test func aRequestCutOffByItsBudgetStopsCounting() async throws {
    let activity = RequestActivity()
    let gate = Gate()
    let server = HTTPListener(
        timeouts: HTTPTimeouts(read: 5, handler: 0.2),
        activity: activity
    ) { _ in
        await gate.wait()
        return .json(["ok": true])
    }
    let port = try await server.start(port: 0)
    defer {
        gate.open()
        server.stop()
    }

    let response = try await RawHTTP.send(request, port: port)

    #expect(response.hasPrefix("HTTP/1.1 503"))
    #expect(await eventually { !activity.isBusy })
}

@Test func aBadRequestIsNeverBusy() async throws {
    let activity = RequestActivity()
    let server = HTTPListener(activity: activity) { _ in .json(["ok": true]) }
    let port = try await server.start(port: 0)
    defer { server.stop() }

    let response = try await RawHTTP.send("NONSENSE\r\n\r\n", port: port)

    #expect(response.hasPrefix("HTTP/1.1 400"))
    #expect(await eventually { !activity.isBusy })
}

@Test func aLocalServerWithNothingInFlightIsIdle() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-activity-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let context = CaptureContext(
        config: RecallConfig(dataDirectory: folder, server: ServerSettings(enabled: true, port: 0)),
        hardware: .heavy,
        database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()),
        mediaFiles: LazyMediaFiles { throw CocoaError(.featureUnsupported) }
    )
    let server = LocalServer(
        context: context,
        control: RecordingControl(dataDirectory: context.dataDirectory)
    )

    #expect(!server.hasActiveRequests)
    try await server.start()
    #expect(!server.hasActiveRequests)
    await server.stop()
    #expect(!server.hasActiveRequests)
}
