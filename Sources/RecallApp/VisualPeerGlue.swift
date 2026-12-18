import Foundation
import RecallKit
import RecallServer

protocol VisualListening: AnyObject {
    func close(session: UUID)
    func closeAll()
    func stop()
}

protocol VisualSessionEnding: AnyObject {
    func end(session: UUID)
    func endAll()
}

extension VisualPairings: VisualSessionEnding {}

protocol VisualPeerSockets: AnyObject, Sendable {
    func recheck(session: UUID) -> Bool
    func close(session: UUID)
    func closeAll()
    func stop()
}

extension PeerListener: VisualPeerSockets {}

final class VisualPeerGlue: VisualListening, @unchecked Sendable {
    private let gate: VisualGate
    private let pairings: any VisualSessionEnding & Sendable
    private let serve: @Sendable (VisualChannel) -> MCPServer
    private let connected: @Sendable (UUID) -> Void
    private let isLocked: @Sendable () -> Bool
    private let lock = NSLock()
    private var listener: (any VisualPeerSockets)?
    private var peers: [UUID: UUID] = [:]

    init(
        gate: VisualGate,
        pairings: any VisualSessionEnding & Sendable,
        serve: @escaping @Sendable (VisualChannel) -> MCPServer,
        connected: @escaping @Sendable (UUID) -> Void = { _ in },
        isLocked: @escaping @Sendable () -> Bool
    ) {
        self.gate = gate
        self.pairings = pairings
        self.serve = serve
        self.connected = connected
        self.isLocked = isLocked
    }

    func attach(_ listener: any VisualPeerSockets) {
        lock.withLock { self.listener = listener }
    }

    func admit(_ admission: PeerAdmission) -> (any PeerSession)? {
        guard !isLocked(), lock.withLock({ listener }) != nil,
            case .signed(let host, let process) = admission.launcher,
            let registration = admission.registration
        else { return nil }
        let evidence = VisualPeerEvidence(
            transport: .signedRelay,
            nonce: admission.nonce,
            observedAt: admission.observedAt,
            userID: admission.userID,
            relay: VisualCodeIdentity(
                team: admission.relay.team,
                identifier: admission.relay.identifier
            ),
            relayProcess: admission.relayProcess.unique,
            launcher: VisualCodeIdentity(team: host.team, identifier: host.identifier),
            launcherProcess: process.unique,
            registration: registration
        )
        guard case .success(let connection) = gate.attest(evidence) else { return nil }
        guard !isLocked() else {
            gate.disconnect(connection)
            return nil
        }
        let peer = admission.session
        lock.withLock { peers[connection.recipient.session] = peer }
        connected(registration)
        let server = serve(VisualChannel(gate: gate, connection: connection))
        return VisualPeerSession(
            serve: { await server.handle($0) },
            live: { [weak self] in
                guard let self, !self.isLocked() else { return false }
                return self.live(peer) && self.gate.isRegistered(connection)
            },
            close: { [weak self] in self?.closePeer(peer) },
            end: { [weak self] in self?.ended(connection, peer: peer) },
            releases: VisualReleases(),
            settle: { [gate] attempt, release in
                gate.settle(attempt: attempt, on: connection, release: release, at: Date())
            }
        )
    }

    func close(session: UUID) {
        guard let peer = lock.withLock({ peers[session] }) else { return }
        closePeer(peer)
    }

    func closeAll() {
        lock.withLock { listener }?.closeAll()
    }

    func stop() {
        lock.withLock { listener }?.stop()
    }

    private func live(_ peer: UUID) -> Bool {
        lock.withLock { listener }?.recheck(session: peer) ?? false
    }

    private func closePeer(_ peer: UUID) {
        lock.withLock { listener }?.close(session: peer)
    }

    private func ended(_ connection: VisualConnection, peer: UUID) {
        gate.disconnect(connection)
        pairings.end(session: connection.recipient.session)
        lock.withLock { peers[connection.recipient.session] = nil }
    }
}

struct VisualPeerSession: PeerSession {
    let serve: @Sendable (Data) async -> Data?
    let live: @Sendable () -> Bool
    let close: @Sendable () -> Void
    let end: @Sendable () -> Void
    let releases: VisualReleases
    let settle: @Sendable (UUID, VisualRelease) -> Void

    func handle(_ message: Data) async -> Data? {
        guard live() else {
            close()
            return nil
        }
        guard let reply = await serve(message) else { return nil }
        let attempt = MCPServer.releasedScreenAttempt(in: reply)
        guard live() else {
            if let attempt { settle(attempt, .nothing) }
            close()
            return nil
        }
        if let attempt { releases.expect(request: message, attempt: attempt) }
        return reply
    }

    func released(_ request: Data, _ release: PeerRelease) {
        guard let (attempt, shared) = releases.take(request: request) else { return }
        let outcome = VisualReleases.outcome(release)
        settle(attempt, shared && outcome == .nothing ? .partial : outcome)
    }

    func ended() {
        end()
    }
}

final class VisualReleases: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [Data: [UUID]] = [:]

    static func outcome(_ release: PeerRelease) -> VisualRelease {
        switch release {
        case .whole: .whole
        case .partial: .partial
        case .none: .nothing
        }
    }

    func expect(request: Data, attempt: UUID) {
        lock.withLock { waiting[request, default: []].append(attempt) }
    }

    func take(request: Data) -> (attempt: UUID, shared: Bool)? {
        lock.withLock {
            guard var attempts = waiting[request], !attempts.isEmpty else { return nil }
            let shared = attempts.count > 1
            let attempt = attempts.removeFirst()
            waiting[request] = attempts.isEmpty ? nil : attempts
            return (attempt, shared)
        }
    }
}
