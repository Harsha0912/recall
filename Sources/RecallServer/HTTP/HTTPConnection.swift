import Foundation
import Network

final class HTTPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let timeouts: HTTPTimeouts
    private let handler: HTTPListener.Handler
    private let activity: RequestActivity
    private let queue = DispatchQueue(label: "io.github.harsha0912.recall.server.connection")
    private var buffer = Data()
    private var finished = false
    private var deadline: DispatchWorkItem?
    private var hold: RequestActivity.Hold?

    init(
        connection: NWConnection,
        timeouts: HTTPTimeouts,
        activity: RequestActivity,
        handler: @escaping HTTPListener.Handler
    ) {
        self.connection = connection
        self.timeouts = timeouts
        self.activity = activity
        self.handler = handler
    }

    func start() {
        connection.start(queue: queue)
        startDeadline(after: timeouts.read) { connection in
            connection.respond(
                .error(APIError(status: 408, code: "timeout", message: "Request timed out."))
            )
        }
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
            [self] data, _, isComplete, error in
            guard !finished else { return }
            if let data {
                buffer.append(data)
            }
            switch HTTPRequestParser.parse(buffer) {
            case .complete(let request):
                hold = activity.begin()
                startDeadline(after: timeouts.handler) { connection in
                    connection.respond(
                        .error(
                            APIError(
                                status: 503,
                                code: "busy",
                                message: "Recall took too long to answer. Try again shortly."
                            )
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

    private func startDeadline(
        after seconds: TimeInterval,
        _ expired: @escaping (HTTPConnection) -> Void
    ) {
        deadline?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            expired(self)
        }
        deadline = item
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func respond(_ response: HTTPResponse) {
        guard !finished else {
            response.delivery?.finish(.nothing)
            return
        }
        if let delivery = response.delivery, !delivery.allowed() {
            delivery.finish(.nothing)
            close()
            return
        }
        finished = true
        startDeadline(after: timeouts.send) { $0.connection.forceCancel() }
        connection.send(
            content: response.serialized(),
            completion: .contentProcessed { [self] error in
                deadline?.cancel()
                response.delivery?.finish(error == nil ? .whole : .partial)
                connection.cancel()
                hold?.end()
            }
        )
    }

    private func close() {
        finished = true
        deadline?.cancel()
        connection.cancel()
        hold?.end()
    }
}
