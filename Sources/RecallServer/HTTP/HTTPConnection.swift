import Foundation
import Network

/// Reads one request from one connection, sends one response, then closes.
///
/// One request per connection keeps the code simple, and local clients
/// open a new connection in well under a millisecond.
final class HTTPConnection: @unchecked Sendable {
    /// A client that sends nothing for this long is dropped, so a stuck
    /// program cannot hold connections open forever.
    static let timeoutSeconds: TimeInterval = 10

    private let connection: NWConnection
    private let handler: HTTPListener.Handler
    private let queue = DispatchQueue(label: "io.github.harsha0912.recall.server.connection")
    // Only touched on `queue`.
    private var buffer = Data()
    private var finished = false

    init(connection: NWConnection, handler: @escaping HTTPListener.Handler) {
        self.connection = connection
        self.handler = handler
    }

    func start() {
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.timeoutSeconds) { [self] in
            respond(.error(APIError(status: 408, code: "timeout", message: "Request timed out.")))
        }
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
            [self] data, _, isComplete, error in
            if let data {
                buffer.append(data)
            }
            switch HTTPRequestParser.parse(buffer) {
            case .complete(let request):
                // A search may wait on the embedding model, so the answer
                // is worked out off this queue and sent back on it.
                Task { [self] in
                    let response = await handler(request)
                    queue.async { self.respond(response) }
                }
            case .invalid(let status, let reason):
                respond(.error(APIError(status: status, code: "bad_request", message: reason)))
            case .incomplete:
                if isComplete || error != nil {
                    close()
                } else {
                    receive()
                }
            }
        }
    }

    private func respond(_ response: HTTPResponse) {
        guard !finished else { return }
        finished = true
        connection.send(
            content: response.serialized(),
            completion: .contentProcessed { [self] _ in connection.cancel() }
        )
    }

    private func close() {
        finished = true
        connection.cancel()
    }
}
