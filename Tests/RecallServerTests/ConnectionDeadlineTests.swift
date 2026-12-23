import Foundation
import Testing

@testable import RecallServer

private let request = "GET /slow HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"

private func listener(handlerSeconds: Double, timeouts: HTTPTimeouts) -> HTTPListener {
    HTTPListener(timeouts: timeouts) { _ in
        try? await Task.sleep(for: .seconds(handlerSeconds))
        return .json(["ok": true])
    }
}

@Test func aSlowHandlerIsNotCutOffByTheReadDeadline() async throws {
    let server = listener(handlerSeconds: 3, timeouts: HTTPTimeouts(read: 2, handler: 3_600))
    let port = try await server.start(port: 0)
    defer { server.stop() }

    let response = try await RawHTTP.send(request, port: port)

    #expect(response.hasPrefix("HTTP/1.1 200"))
}

@Test func aHandlerThatRunsPastItsBudgetGetsServiceUnavailable() async throws {
    let server = listener(handlerSeconds: 3_600, timeouts: HTTPTimeouts(read: 300, handler: 0.5))
    let port = try await server.start(port: 0)
    defer { server.stop() }

    let response = try await RawHTTP.send(request, port: port)

    #expect(response.hasPrefix("HTTP/1.1 503"))
}
