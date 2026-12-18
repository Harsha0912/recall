import Foundation
import RecallKit
import RecallServer

struct VisualRegisteredTrust: VisualTrust {
    let relay: VisualCodeIdentity?
    let registrations: VisualRegistrations
    let pairings: VisualPairings
    let isLocked: @Sendable () -> Bool
    let issued = VisualIssuedCodes()

    func owner(of registration: UUID) -> String? {
        registrations.owner(of: registration)?.rawValue
    }

    func pair(_ recipient: VisualRecipient) -> VisualPairing {
        guard !isLocked(), let (kind, host) = Self.parts(of: recipient) else { return .refused }
        let answer = pairings.request(
            session: recipient.session,
            kind: kind,
            registration: recipient.registration,
            host: host
        )
        guard !isLocked() else {
            pairings.end(session: recipient.session)
            return .refused
        }
        switch answer {
        case .pending(let code, let until):
            issued.note(code, for: recipient.session, keeping: Set(pairings.sessions.map(\.id)))
            return .pending(code: code, until: until)
        case .paired: return .paired
        case .refused: return .refused
        }
    }

    func isPaired(_ recipient: VisualRecipient) -> Bool {
        guard !isLocked(), let (kind, host) = Self.parts(of: recipient) else { return false }
        return pairings.isPaired(
            session: recipient.session,
            kind: kind,
            registration: recipient.registration,
            host: host
        )
    }

    func end(session: UUID) {
        pairings.end(session: session)
        issued.forget(session)
    }

    func pairingCode(of session: UUID) -> String? {
        guard pairings.sessions.contains(where: { $0.id == session && !$0.isWaiting }) else {
            return nil
        }
        return issued.code(for: session)
    }

    private static func parts(of recipient: VisualRecipient) -> (VisualClientKind, VisualHost)? {
        guard let kind = VisualClientKind(rawValue: recipient.client.kind),
            let host = VisualHost(
                team: recipient.client.launcher.team,
                identifier: recipient.client.launcher.identifier
            )
        else { return nil }
        return (kind, host)
    }
}

final class VisualIssuedCodes: @unchecked Sendable {
    private let lock = NSLock()
    private var codes: [UUID: String] = [:]

    func note(_ code: String, for session: UUID, keeping live: Set<UUID>) {
        lock.withLock {
            codes = codes.filter { live.contains($0.key) }
            codes[session] = code
        }
    }

    func code(for session: UUID) -> String? {
        lock.withLock { codes[session] }
    }

    func forget(_ session: UUID) {
        lock.withLock { _ = codes.removeValue(forKey: session) }
    }
}
