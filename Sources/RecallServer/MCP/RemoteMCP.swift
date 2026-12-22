import CryptoKit
import Foundation
import os

package struct RemoteAuthorization: Codable, Equatable, Sendable {
    package let id: UUID
    fileprivate let verifier: Data

    package static func create() -> (Self, String) {
        let token = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
        return (Self(id: UUID(), verifier: digest(token)), token)
    }

    private static func digest(_ token: String) -> Data {
        Data(SHA256.hash(data: Data(token.utf8)))
    }

    package func accepts(_ authorization: String?) -> Bool {
        guard let authorization, authorization.hasPrefix("Bearer "), authorization.utf8.count == 51
        else { return false }
        let candidate = Self.digest(String(authorization.dropFirst(7)))
        return SymmetricKey(data: candidate) == SymmetricKey(data: verifier)
    }
}

package struct RemotePairing: Codable, Equatable, VisualTrust {
    package static let kind = "personal-remote"
    package let id: UUID
    package let fullImages: Bool
    private let verifier: Data

    package static func create(fullImages: Bool) -> (RemotePairing, String) {
        let (key, token) = RemoteAuthorization.create()
        return (Self(id: key.id, fullImages: fullImages, verifier: key.verifier), token)
    }

    package var authorization: RemoteAuthorization {
        RemoteAuthorization(id: id, verifier: verifier)
    }

    package var relay: VisualCodeIdentity? { nil }

    package func owner(of registration: UUID) -> String? {
        registration == id ? Self.kind : nil
    }

    package func permission(for recipient: VisualRecipient) -> VisualPermission? {
        guard recipient.registration == id, recipient.client.kind == Self.kind else { return nil }
        return fullImages ? .full(id) : .review
    }
}

package final class RemoteMCP: Sendable {
    private struct Session: Sendable {
        let server: MCPServer
        let connection: VisualConnection?
        let created = ContinuousClock.now
    }

    private struct Revision: Equatable, Sendable {
        let inode: UInt64
        let seconds: Int
        let nanos: Int

        init(_ url: URL) {
            var info = stat()
            _ = lstat(url.path, &info)
            inode = info.st_ino
            seconds = info.st_ctimespec.tv_sec
            nanos = info.st_ctimespec.tv_nsec
        }
    }

    private struct State {
        var revision: Revision?
        var revoked = false
        var epoch = UUID()
        var sessions: [String: Session] = [:]
        var listener: HTTPListener?
        var localHost: String?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let pairing: RemotePairing
    private let additionalAuthorization: @Sendable () -> RemoteAuthorization?
    private let queries: RecallQueries
    private let available: @Sendable () -> Bool
    private let initialized: @Sendable () -> Void
    private let imagesAllowed: @Sendable () -> Bool
    package var hasActiveRequests: Bool {
        state.withLock { $0.listener?.hasActiveRequests == true }
    }
    private let publicHost: (@Sendable () -> String?)?
    package let gate: VisualGate?

    package init(
        queries: RecallQueries,
        pairing: RemotePairing,
        available: @escaping @Sendable () -> Bool,
        additionalAuthorization: @escaping @Sendable () -> RemoteAuthorization? = { nil },
        origin: (any VisualOrigin)? = nil,
        publicHost: (@Sendable () -> String?)? = nil,
        imagesAllowed: @escaping @Sendable () -> Bool = { true },
        initialized: @escaping @Sendable () -> Void = {},
        approvalWait: Duration = .seconds(20),
        onEvent: @escaping @Sendable (VisualEvent) -> Void = { _ in },
        clock: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        pause: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        }
    ) {
        self.queries = queries
        self.pairing = pairing
        self.additionalAuthorization = additionalAuthorization
        self.available = available
        self.publicHost = publicHost
        self.initialized = initialized
        self.imagesAllowed = imagesAllowed
        gate = origin.map {
            var limits = VisualLimits()
            limits.regions = true
            limits.wait = approvalWait
            return VisualGate(
                trust: pairing,
                origin: $0,
                locked: { !available() || !imagesAllowed() },
                limits: limits,
                onEvent: onEvent,
                clock: clock,
                pause: pause
            )
        }
    }

    package func start(port: UInt16) async throws -> UInt16 {
        let listener = HTTPListener(refusal: { [weak self] in self?.refusal(of: $0) }) {
            [weak self] request in
            guard let self else { return HTTPResponse(status: 503) }
            return await self.respond(request)
        }
        let actual = try await listener.start(port: port)
        guard
            state.withLock({ value in
                guard !value.revoked, value.listener == nil else { return false }
                value.listener = listener
                value.localHost = "127.0.0.1:\(actual)"
                return true
            })
        else {
            listener.stop()
            throw CancellationError()
        }
        return actual
    }

    private func refreshControl() -> UUID {
        let revision = Revision(queries.recordingControl.fileURL)
        return state.withLock { value in
            if value.revision != revision {
                value.revision = revision
                value.epoch = UUID()
                value.sessions.removeAll()
                gate?.revokeAll()
            }
            return value.epoch
        }
    }

    package func invalidateSessions() {
        state.withLock {
            $0.epoch = UUID()
            $0.sessions.removeAll()
        }
        gate?.revokeAll()
    }

    package func revoke() {
        state.withLock { $0.revoked = true }
        invalidateSessions()
    }

    package func stop() {
        revoke()
        let listener = state.withLock { $0.listener }
        listener?.stop()
    }

    private func validHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        if let publicHost {
            guard let dns = publicHost()?.lowercased() else { return false }
            return host == dns || host == dns + ":8443"
        }
        return state.withLock { $0.localHost == host }
    }

    private func makeSession() -> Session? {
        guard let gate, imagesAllowed() else {
            return Session(server: MCPServer(queries: queries), connection: nil)
        }
        guard let connection = gate.remoteConnection(for: pairing) else { return nil }
        let channel = VisualChannel(gate: gate, connection: connection)
        return Session(server: MCPServer(queries: queries, visual: channel), connection: connection)
    }

    private func unavailable() -> HTTPResponse {
        queries.database.isInPlace ? HTTPResponse(status: 503) : .error(.historyMoved)
    }

    func refusal(of request: HTTPRequest) -> HTTPResponse? {
        let headers = request.headers
        guard request.path == "/mcp", request.query.isEmpty else {
            return HTTPResponse(status: 404)
        }
        guard headers["origin"] == nil, validHost(headers["host"]) else {
            return HTTPResponse(status: 403)
        }
        let header = headers["authorization"]
        guard !state.withLock({ $0.revoked }),
            pairing.authorization.accepts(header)
                || additionalAuthorization()?.accepts(header) == true
        else {
            return HTTPResponse(status: 401, headers: ["WWW-Authenticate": "Bearer"])
        }
        guard queries.database.isInPlace else { return .error(.historyMoved) }
        return nil
    }

    func respond(_ request: HTTPRequest) async -> HTTPResponse {
        if let refused = refusal(of: request) { return refused }
        let headers = request.headers
        let epoch = refreshControl()
        guard available() else { return unavailable() }
        let supplied = headers["mcp-session-id"]
        if request.method == "DELETE", let supplied {
            guard let old = state.withLock({ $0.sessions.removeValue(forKey: supplied) }) else {
                return HTTPResponse(status: 404)
            }
            if let connection = old.connection { gate?.disconnect(connection) }
            return HTTPResponse(status: 204)
        }
        guard request.method == "POST" else {
            return HTTPResponse(status: 405, headers: ["Allow": "POST, DELETE"])
        }
        guard
            headers["content-type"]?.lowercased().split(separator: ";").first == "application/json",
            let message = try? JSONDecoder().decode(JSONValue.self, from: request.body).objectValue,
            message["jsonrpc"] == "2.0", let method = message["method"]?.stringValue
        else { return HTTPResponse(status: 400) }
        if let version = headers["mcp-protocol-version"],
            !MCPServer.protocolVersions.contains(version)
        {
            return HTTPResponse(status: 400)
        }
        let session: Session
        let key: String?
        if method == "initialize" {
            guard supplied == nil, message["id"] != nil, message["id"] != .null,
                message["params"]?.objectValue != nil
            else { return HTTPResponse(status: 400) }
        }
        if method == "initialize", gate != nil {
            guard let created = makeSession() else { return HTTPResponse(status: 503) }
            let fresh = created.connection?.recipient.session.uuidString ?? UUID().uuidString
            let removed = state.withLock { value -> Session? in
                guard !value.revoked, value.epoch == epoch else { return created }
                value.sessions[fresh] = created
                guard value.sessions.count > 32,
                    let oldest = value.sessions.min(by: { $0.value.created < $1.value.created })
                else { return nil }
                return value.sessions.removeValue(forKey: oldest.key)
            }
            if let connection = removed?.connection { gate?.disconnect(connection) }
            session = created
            key = fresh
        } else if let supplied {
            guard let found = state.withLock({ $0.sessions[supplied] }) else {
                return HTTPResponse(status: 404)
            }
            session = found
            key = supplied
        } else {
            session = Session(server: MCPServer(queries: queries), connection: nil)
            key = nil
        }
        let live: @Sendable () -> Bool = { [self] in
            refreshControl() == epoch && available() && validHost(headers["host"])
                && state.withLock { value in
                    !value.revoked && epoch == value.epoch
                        && (key.map { value.sessions[$0] != nil } ?? true)
                }
        }
        guard live() else { return unavailable() }
        guard let reply = await session.server.handle(request.body) else {
            if method == "notifications/initialized", supplied != nil || gate == nil,
                message["id"] == nil,
                message["params"] == nil || message["params"]?.objectValue != nil, live()
            {
                initialized()
            }
            return HTTPResponse(status: 202)
        }
        let attempt = MCPServer.releasedScreenAttempt(in: reply)
        let delivery = HTTPResponse.Delivery(
            allowed: { [gate] in
                guard live() else { return false }
                guard let attempt else { return true }
                guard let connection = session.connection, let gate else { return false }
                return gate.permitsRelease(of: attempt, on: connection)
            },
            finish: { [gate] outcome in
                if let attempt, let connection = session.connection {
                    gate?.settle(attempt: attempt, on: connection, release: outcome, at: Date())
                }
            }
        )
        guard delivery.allowed() else {
            delivery.finish(.nothing)
            return unavailable()
        }
        var result = HTTPResponse(
            status: 200,
            headers: ["Content-Type": "application/json"],
            body: reply
        )
        if method == "initialize" { result.headers["Mcp-Session-Id"] = key }
        result.delivery = delivery
        return result
    }
}
