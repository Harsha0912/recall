import Foundation
import Network

/// Reads one request from one connection, sends one response, then closes.
///
/// One request per connection keeps the code simple, and local clients
/// open a new connection in well under a millisecond.
final class HTTPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let timeouts: HTTPTimeouts
    private let handler: HTTPListener.Handler
    private let queue = DispatchQueue(label: "io.github.harsha0912.recall.server.connection")
    // Only touched on `queue`.
    private var buffer = Data()
    private var finished = false
    private var deadline: DispatchWorkItem?

    init(
        connection: NWConnection,
        timeouts: HTTPTimeouts,
        handler: @escaping HTTPListener.Handler
    ) {
        self.connection = connection
        self.timeouts = timeouts
        self.handler = handler
    }

    func start() {
        connection.start(queue: queue)
        startDeadline(after: timeouts.read) {
            .error(APIError(status: 408, code: "timeout", message: "Request timed out."))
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
                // The request is in, so the read deadline is done. The
                // handler gets its own, longer one: a search may wait on
                // the embedding model. Its answer is worked out off this
                // queue and sent back on it.
                startDeadline(after: timeouts.handler) {
                    .error(
                        APIError(
                            status: 503,
                            code: "busy",
                            message: "Recall took too long to answer. Try again shortly."
                        )
                    )
                }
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

    /// Replaces any running deadline with one that sends `response` after
    /// `seconds`, unless an answer went out first. Runs on `queue`.
    private func startDeadline(
        after seconds: TimeInterval,
        _ response: @escaping () -> HTTPResponse
    ) {
        deadline?.cancel()
        let item = DispatchWorkItem { [self] in respond(response()) }
        deadline = item
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func respond(_ response: HTTPResponse) {
        guard !finished else { return }
        finished = true
        deadline?.cancel()
        connection.send(
            content: response.serialized(),
            completion: .contentProcessed { [self] _ in connection.cancel() }
        )
    }

    private func close() {
        finished = true
        deadline?.cancel()
        connection.cancel()
    }
}
