import Foundation
import Network

package enum DriveLoopbackError: Error, Equatable, CustomStringConvertible, LocalizedError {
    case unavailable, denied, timedOut, browser

    package var description: String {
        switch self {
        case .unavailable: "Could not open the local Google Drive sign-in address."
        case .denied: "Google Drive sign-in was declined."
        case .timedOut: "Google Drive sign-in timed out. Please try again."
        case .browser: "Could not start Google Drive sign-in in the browser."
        }
    }

    package var errorDescription: String? { description }
}

package struct DriveLoopback: Sendable {
    private let timeout: TimeInterval

    package init() { timeout = 300 }

    init(timeout: TimeInterval) { self.timeout = timeout }

    package func code(
        state: String,
        start: @escaping @Sendable (URL) async throws -> Void
    ) async throws -> (code: String, redirect: URL) {
        try Task.checkCancellation()
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.acceptLocalOnly = true
        guard !state.isEmpty, let listener = try? NWListener(using: parameters) else {
            throw DriveLoopbackError.unavailable
        }
        let session = CallbackSession(listener: listener, state: state)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                session.begin(continuation, timeout: timeout, start: start)
                if Task.isCancelled { session.cancel() }
            }
        } onCancel: {
            session.cancel()
        }
    }
}

private final class CallbackSession: @unchecked Sendable {
    typealias Reply = CheckedContinuation<(code: String, redirect: URL), Error>

    private let queue = DispatchQueue(label: "recall.drive.callback")
    private let listener: NWListener
    private let state: String
    private var reply: Reply?
    private var redirect: URL?
    private var browser: Task<Void, Never>?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(listener: NWListener, state: String) {
        self.listener = listener
        self.state = state
    }

    func begin(
        _ continuation: Reply,
        timeout: TimeInterval,
        start: @escaping @Sendable (URL) async throws -> Void
    ) {
        queue.async { [self] in
            reply = continuation
            listener.stateUpdateHandler = { [weak self] status in
                guard let self, self.reply != nil else { return }
                switch status {
                case .ready:
                    guard self.browser == nil else { return }
                    guard let port = self.listener.port,
                        let url = URL(string: "http://127.0.0.1:\(port.rawValue)/oauth2/callback")
                    else {
                        self.finish(.failure(DriveLoopbackError.unavailable))
                        return
                    }
                    self.redirect = url
                    self.browser = Task {
                        do {
                            try Task.checkCancellation()
                            try await start(url)
                        } catch {
                            self.queue.async { self.finish(.failure(DriveLoopbackError.browser)) }
                        }
                    }
                case .failed, .waiting:
                    self.finish(.failure(DriveLoopbackError.unavailable))
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self, let redirect = self.redirect else {
                    connection.cancel()
                    return
                }
                self.accept(connection, redirect: redirect)
            }
            listener.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.finish(.failure(DriveLoopbackError.timedOut))
            }
        }
    }

    func cancel() {
        queue.async { self.finish(.failure(CancellationError())) }
    }

    private func finish(_ result: Result<(code: String, redirect: URL), Error>) {
        guard let reply else { return }
        self.reply = nil
        listener.cancel()
        browser?.cancel()
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
        reply.resume(with: result)
    }

    private func accept(_ connection: NWConnection, redirect: URL) {
        guard reply != nil, connections.count < 8 else {
            connection.cancel()
            return
        }
        connections[ObjectIdentifier(connection)] = connection
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 5) { [weak self, weak connection] in
            guard let connection else { return }
            self?.close(connection)
        }
        read(connection, redirect: redirect, buffer: Data())
    }

    private func close(_ connection: NWConnection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }

    private func read(_ connection: NWConnection, redirect: URL, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384 - buffer.count) {
            [self] bytes, _, complete, error in
            guard connections[ObjectIdentifier(connection)] != nil, let bytes else {
                close(connection)
                return
            }
            let request = buffer + bytes
            guard let end = request.range(of: Data("\r\n\r\n".utf8)) else {
                if complete || error != nil || request.count >= 16_384 {
                    close(connection)
                } else {
                    read(connection, redirect: redirect, buffer: request)
                }
                return
            }
            let header = String(decoding: request[..<end.lowerBound], as: UTF8.self)
            let result = parse(header, redirect: redirect)
            let status = result == nil ? "400 Bad Request" : "200 OK"
            let body =
                result == nil
                ? "Invalid sign-in request."
                : """
                <!doctype html><meta charset="utf-8"><title>Recall</title>
                <script>history.replaceState(null, "", location.pathname)</script>
                You can close this window and return to Recall.
                """
            let response = [
                "HTTP/1.1 \(status)", "Content-Type: text/html; charset=utf-8",
                "Content-Length: \(body.utf8.count)", "Cache-Control: no-store",
                "Referrer-Policy: no-referrer", "Connection: close", "", body,
            ].joined(separator: "\r\n")
            connections.removeValue(forKey: ObjectIdentifier(connection))
            connection.send(
                content: Data(response.utf8),
                completion: .contentProcessed { _ in
                    connection.cancel()
                }
            )
            if let result { finish(result) }
        }
    }

    private func parse(_ header: String, redirect: URL) -> Result<
        (code: String, redirect: URL), Error
    >? {
        let lines = header.components(separatedBy: "\r\n")
        let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
        guard let port = redirect.port, hosts.count == 1,
            hosts.first?.dropFirst(5).trimmingCharacters(in: .whitespaces) == "127.0.0.1:\(port)",
            let line = lines.first?.split(separator: " ", omittingEmptySubsequences: false),
            line.count == 3, line[0] == "GET", line[2] == "HTTP/1.1",
            let url = URLComponents(string: String(line[1]), encodingInvalidCharacters: false),
            url.scheme == nil, url.host == nil, url.fragment == nil,
            url.percentEncodedPath == redirect.path, let items = url.queryItems,
            items.filter({ $0.name == "state" }).map(\.value) == [state]
        else { return nil }
        let codes = items.filter { $0.name == "code" }
        let errors = items.filter { $0.name == "error" }
        if codes.isEmpty, errors.count == 1, let error = errors.first?.value, !error.isEmpty {
            return .failure(DriveLoopbackError.denied)
        }
        guard errors.isEmpty, codes.count == 1, let code = codes.first?.value,
            !code.isEmpty, code.utf8.allSatisfy({ (33...126).contains($0) })
        else { return nil }
        return .success((code, redirect))
    }
}
