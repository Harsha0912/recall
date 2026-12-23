import Foundation
import Testing
import os

@testable import RecallServer

private let request = "GET /x HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"

private final class WeakActivity {
    weak var value: RequestActivity?

    init(_ value: RequestActivity) {
        self.value = value
    }
}

private final class Client: Sendable {
    private let socket: Int32

    init(port: UInt16) throws {
        socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 60, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var target = sockaddr_in()
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = port.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &target.sin_addr)
        let connected = withUnsafePointer(to: &target) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { throw RawHTTP.ConnectFailed(code: errno) }
    }

    deinit {
        close(socket)
    }

    func send(_ text: String) {
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBytes { Darwin.send(socket, $0.baseAddress, bytes.count, 0) }
    }

    func readSlowly(after wait: TimeInterval = 0) async -> Data {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread { [self] in
                Thread.sleep(forTimeInterval: wait)
                var buffer = [UInt8](repeating: 0, count: 1 << 20)
                var received = Data()
                while true {
                    let count = recv(socket, &buffer, buffer.count, 0)
                    guard count > 0 else { break }
                    received.append(contentsOf: buffer[0..<count])
                    usleep(5_000)
                }
                continuation.resume(returning: received)
            }
        }
    }
}

private func reply(to text: String, port: UInt16) async throws -> String {
    let client = try Client(port: port)
    client.send(text)
    return String(decoding: await client.readSlowly(), as: UTF8.self)
}

private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<1_500 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

private func releases(
    timeouts: HTTPTimeouts = .standard,
    handler: @escaping HTTPListener.Handler = { _ in .json(["ok": true]) },
    visit: (UInt16) async throws -> Void
) async throws -> Bool {
    let held: WeakActivity
    do {
        let activity = RequestActivity()
        held = WeakActivity(activity)
        let server = HTTPListener(timeouts: timeouts, activity: activity, handler: handler)
        let port = try await server.start(port: 0)
        try await visit(port)
        #expect(await eventually { !activity.isBusy })
        server.stop()
    }
    return await eventually { held.value == nil }
}

@Test func anAnsweredConnectionIsReleased() async throws {
    let released = try await releases { port in
        for _ in 0..<5 {
            let answer = try await reply(to: request, port: port)
            #expect(answer.hasPrefix("HTTP/1.1 200"))
        }
    }

    #expect(released)
}

@Test func aRefusedConnectionIsReleased() async throws {
    let released = try await releases { port in
        let answer = try await reply(to: "NONSENSE\r\n\r\n", port: port)
        #expect(answer.hasPrefix("HTTP/1.1 400"))
    }

    #expect(released)
}

@Test func aConnectionThatNeverAsksIsReleased() async throws {
    let released = try await releases(timeouts: HTTPTimeouts(read: 0.2, handler: 60)) { port in
        let answer = try await reply(to: "GET /x", port: port)
        #expect(answer.hasPrefix("HTTP/1.1 408"))
    }

    #expect(released)
}

@Test func aConnectionCutOffByItsBudgetIsReleased() async throws {
    let released = try await releases(
        timeouts: HTTPTimeouts(read: 60, handler: 0.2),
        handler: { _ in
            try? await Task.sleep(for: .seconds(1))
            return .json(["ok": true])
        },
        visit: { port in
            let answer = try await reply(to: request, port: port)
            #expect(answer.hasPrefix("HTTP/1.1 503"))
        }
    )

    #expect(released)
}

@Test func aClientThatLeavesMidRequestIsReleased() async throws {
    let released = try await releases(
        handler: { _ in
            try? await Task.sleep(for: .milliseconds(200))
            return .json(["ok": true])
        },
        visit: { port in
            for _ in 0..<5 {
                try Client(port: port).send(request)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    )

    #expect(released)
}

@Test func aReplyThatIsNoLongerAllowedIsReleased() async throws {
    let outcomes = OSAllocatedUnfairLock(initialState: [VisualRelease]())
    let released = try await releases(
        handler: { _ in
            var response = HTTPResponse.json(["ok": true])
            response.delivery = HTTPResponse.Delivery(
                allowed: { false },
                finish: { outcome in outcomes.withLock { $0.append(outcome) } }
            )
            return response
        },
        visit: { port in
            let answer = try await reply(to: request, port: port)
            #expect(answer.isEmpty)
        }
    )

    #expect(released)
    #expect(outcomes.withLock { $0 } == [.nothing])
}

private func bigReply(
    _ outcomes: OSAllocatedUnfairLock<[VisualRelease]>
) -> HTTPListener.Handler {
    { _ in
        var response = HTTPResponse(status: 200, body: Data(repeating: 7, count: 8_000_000))
        response.delivery = HTTPResponse.Delivery(
            allowed: { true },
            finish: { outcome in outcomes.withLock { $0.append(outcome) } }
        )
        return response
    }
}

@Test func aClientThatStopsReadingIsLetGo() async throws {
    let outcomes = OSAllocatedUnfairLock(initialState: [VisualRelease]())
    let activity = RequestActivity()
    let server = HTTPListener(
        timeouts: HTTPTimeouts(read: 60, handler: 60, send: 0.5),
        activity: activity,
        handler: bigReply(outcomes)
    )
    let port = try await server.start(port: 0)
    defer { server.stop() }
    let client = try Client(port: port)
    client.send(request)

    #expect(await eventually { !outcomes.withLock { $0.isEmpty } })

    #expect(outcomes.withLock { $0 } == [.partial])
    #expect(await eventually { !activity.isBusy })
    let next = try await reply(to: "NONSENSE\r\n\r\n", port: port)
    #expect(next.hasPrefix("HTTP/1.1 400"))
    withExtendedLifetime(client) {}
}

@Test func aSlowReaderStillGetsTheWholeReply() async throws {
    let outcomes = OSAllocatedUnfairLock(initialState: [VisualRelease]())
    let activity = RequestActivity()
    let server = HTTPListener(
        timeouts: HTTPTimeouts(read: 2, handler: 60, send: 60),
        activity: activity,
        handler: bigReply(outcomes)
    )
    let port = try await server.start(port: 0)
    defer { server.stop() }
    let client = try Client(port: port)
    client.send(request)

    let received = await client.readSlowly(after: 2.5)

    #expect(received.count > 8_000_000)
    #expect(await eventually { !activity.isBusy })
    #expect(outcomes.withLock { $0 } == [.whole])
}
