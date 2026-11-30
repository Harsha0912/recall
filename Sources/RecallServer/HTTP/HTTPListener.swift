import Foundation
import Network

/// Accepts TCP connections on 127.0.0.1 and answers each one with `handler`.
///
/// Built on Apple's Network framework, so the server needs no outside
/// library. It never advertises itself with Bonjour, because it never sets
/// a `service`.
final class HTTPListener: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    private let handler: Handler
    private let timeouts: HTTPTimeouts
    private let queue = DispatchQueue(label: "io.github.harsha0912.recall.server")
    // Only touched on `queue`.
    private var listener: NWListener?

    init(timeouts: HTTPTimeouts = .standard, handler: @escaping Handler) {
        self.timeouts = timeouts
        self.handler = handler
    }

    /// The listener settings. Pinning the local endpoint to 127.0.0.1 means
    /// the socket is bound to loopback only, so other machines cannot even
    /// open a connection. Kept separate so a test can check it.
    static func parameters(port: UInt16) -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(
            host: NWEndpoint.Host(RecallServer.bindAddress),
            port: NWEndpoint.Port(rawValue: port) ?? .any
        )
        parameters.acceptLocalOnly = true
        return parameters
    }

    /// Starts listening and returns the port. Pass 0 to let macOS pick a
    /// free port, which is what the tests do.
    func start(port: UInt16) async throws -> UInt16 {
        let listener = try NWListener(using: Self.parameters(port: port))
        listener.newConnectionHandler = { [handler, timeouts] connection in
            HTTPConnection(connection: connection, timeouts: timeouts, handler: handler).start()
        }
        return try await withCheckedThrowingContinuation { continuation in
            let reply = OnceReply(continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    reply.resume(returning: listener.port?.rawValue ?? port)
                case .failed(let error), .waiting(let error):
                    listener.cancel()
                    reply.resume(throwing: ServerStartError(port: port, underlying: error))
                default:
                    break
                }
            }
            queue.async {
                self.listener = listener
                listener.start(queue: self.queue)
            }
        }
    }

    /// Stops accepting connections. Requests already being answered finish.
    func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
        }
    }
}

/// The server could not start. The message says why in plain words.
public struct ServerStartError: Error, CustomStringConvertible {
    public var port: UInt16
    var underlying: NWError

    public var description: String {
        if case .posix(.EADDRINUSE) = underlying {
            return "Port \(port) on 127.0.0.1 is already in use by another program. "
                + "Quit that program, or pick another port with \"server\": {\"port\": ...} "
                + "in config.json."
        }
        return "Could not listen on 127.0.0.1:\(port): \(underlying)"
    }
}

/// Resumes a continuation once. The listener can report several states,
/// and resuming twice would crash.
private final class OnceReply: @unchecked Sendable {
    private var continuation: CheckedContinuation<UInt16, Error>?
    private let lock = NSLock()

    init(_ continuation: CheckedContinuation<UInt16, Error>) {
        self.continuation = continuation
    }

    func resume(returning port: UInt16) {
        take()?.resume(returning: port)
    }

    func resume(throwing error: Error) {
        take()?.resume(throwing: error)
    }

    private func take() -> CheckedContinuation<UInt16, Error>? {
        lock.lock()
        defer { lock.unlock() }
        let taken = continuation
        continuation = nil
        return taken
    }
}
