import Foundation
import Network

final class HTTPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let timeouts: HTTPTimeouts
    private let handler: HTTPListener.Handler
    private let refusal: HTTPListener.Refusal
    private let activity: RequestActivity
    private let lanes: RequestLanes
    private let queue = DispatchQueue(label: "io.github.harsha0912.recall.server.connection")
    private var buffer = Data()
    var trace: ServerTrace?
    private var number = 0
    private func mark(_ text: String) { trace?.mark("server c\(number) " + text) }
    private var finished = false
    private var deadline: DispatchWorkItem?
    private var hold: RequestActivity.Hold?
    private var work: Task<Void, Never>?

    init(
        connection: NWConnection,
        timeouts: HTTPTimeouts,
        activity: RequestActivity,
        lanes: RequestLanes,
        refusal: @escaping HTTPListener.Refusal,
        handler: @escaping HTTPListener.Handler
    ) {
        self.connection = connection
        self.timeouts = timeouts
        self.activity = activity
        self.lanes = lanes
        self.refusal = refusal
        self.handler = handler
    }

    func start() {
        number = trace?.nextConnection() ?? 0
        mark("connection accepted")
        if trace != nil {
            connection.stateUpdateHandler = { [weak self] state in self?.mark("connection \(state)") }
        }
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
                mark("request read \(request.method) \(request.path)")
                let size = QuestionSize(of: request)
                let takesTurn = size?.takesTurn == true
                startDeadline(after: timeouts.handler) { connection in
                    if takesTurn { connection.work?.cancel() }
                    connection.respond(.error(APIError.busy))
                }
                work = lanes.start { [self] in
                    mark("thread started")
                    let refused = takesTurn ? refusal(request) : nil
                    mark("key checked")
                    let response: HTTPResponse
                    if let refused {
                        response = refused
                    } else {
                        response = await ServerTrace.$current.withValue(trace) {
                            await lanes.answer(size) {
                                self.mark("running")
                                let answer = await self.handler(request)
                                self.mark("ran")
                                return answer
                            }
                        }
                    }
                    queue.async { self.respond(response) }
                }
                if takesTurn { watchForHangUp() }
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

    private func watchForHangUp() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
            [self] _, _, isComplete, error in
            guard !finished else { return }
            guard isComplete || error != nil else { return watchForHangUp() }
            work?.cancel()
            close()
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
        mark("answering \(response.status)")
        finished = true
        startDeadline(after: timeouts.send) { $0.connection.forceCancel() }
        connection.send(
            content: response.serialized(),
            completion: .contentProcessed { [self] error in
                mark("answer sent \(String(describing: error))")
                deadline?.cancel()
                response.delivery?.finish(error == nil ? .whole : .partial)
                connection.cancel()
                hold?.end()
            }
        )
    }

    private func close() {
        mark("closing without an answer")
        finished = true
        deadline?.cancel()
        connection.cancel()
        hold?.end()
    }
}
