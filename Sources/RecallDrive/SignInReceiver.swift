import Foundation
import Network

public final class SignInReceiver: @unchecked Sendable {
    public let redirect: URL
    private let listener: NWListener
    private let callbacks: OneShot<URL>

    public init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "io.github.harsha0912.recall.drive.signin")
        let callbacks = OneShot<URL>()
        self.callbacks = callbacks
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            SignInReceiver.read(connection, Data(), into: callbacks)
        }
        let ready = OneShot<UInt16>()
        listener.stateUpdateHandler = { [listener] state in
            switch state {
            case .ready:
                let port: Result<UInt16, Error>? = listener.port.map { .success($0.rawValue) }
                ready.deliver(port ?? .failure(SignInError.badAddress))
            case .failed(let error), .waiting(let error):
                ready.deliver(.failure(error))
                callbacks.deliver(.failure(error))
            default:
                break
            }
        }
        listener.start(queue: queue)
        self.listener = listener
        do {
            var parts = URLComponents()
            parts.scheme = "http"
            parts.host = "127.0.0.1"
            parts.port = Int(try await ready.value())
            parts.path = "/"
            guard let url = parts.url else { throw SignInError.badAddress }
            redirect = url
        } catch {
            listener.cancel()
            throw error
        }
    }

    public func callback() async throws -> URL {
        try await withTaskCancellationHandler {
            try await callbacks.value()
        } onCancel: {
            callbacks.deliver(.failure(CancellationError()))
        }
    }

    public func stop() {
        listener.cancel()
        callbacks.deliver(.failure(CancellationError()))
    }

    static let donePage =
        "<!doctype html><meta charset=\"utf-8\"><title>Recall</title>"
        + "<p>Recall got Google's answer. You can close this tab and go back to Recall.</p>"

    static let limit = 16_384

    static func callback(in request: Data) -> URL? {
        let text = String(decoding: request, as: UTF8.self)
        guard text.contains("\r\n\r\n"),
            let line = text.components(separatedBy: "\r\n").first
        else { return nil }
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET", parts[1].hasPrefix("/?") else { return nil }
        return URL(string: "http://127.0.0.1" + parts[1])
    }

    private static func read(
        _ connection: NWConnection,
        _ buffer: Data,
        into callbacks: OneShot<URL>
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: limit) { data, _, end, fail in
            let request = buffer + (data ?? Data())
            let headEnded = String(decoding: request, as: UTF8.self).contains("\r\n\r\n")
            if let url = callback(in: request) {
                reply(connection, status: "200 OK", body: donePage)
                callbacks.deliver(.success(url))
            } else if headEnded || request.count > limit || end || fail != nil {
                reply(connection, status: "404 Not Found", body: "Not found.")
            } else {
                read(connection, request, into: callbacks)
            }
        }
    }

    private static func reply(_ connection: NWConnection, status: String, body: String) {
        let response =
            "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(
            content: Data(response.utf8),
            completion: .contentProcessed { _ in connection.cancel() }
        )
    }
}

final class OneShot<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Value, Error>?
    private var waiter: CheckedContinuation<Value, Error>?

    func deliver(_ outcome: Result<Value, Error>) {
        let waiting: CheckedContinuation<Value, Error>? = lock.withLock {
            guard result == nil else { return nil }
            result = outcome
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume(with: outcome)
    }

    func value() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            let done: Result<Value, Error>? = lock.withLock {
                if result == nil { waiter = continuation }
                return result
            }
            if let done { continuation.resume(with: done) }
        }
    }
}
