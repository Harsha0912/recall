import Foundation

struct RemoteSearchBinding: Equatable, Sendable, Codable {
    enum Audience: Equatable, Sendable, Codable {
        case unknown
        case bot(UUID)
        case account
    }

    enum Scope: Equatable, Sendable, Codable {
        case onDemandRetainedScreenTextAndTranscriptSearch
    }

    enum Context: Equatable, Sendable, Codable {
        case unknown, privateOwner, shared, team
    }

    let account: UUID
    let client: UUID
    let resource: UUID
    let audience: Audience
    let scope: Scope
    let policyRevision: UUID
    let context: Context

    func permits(_ caller: Self) -> Bool {
        guard context == .privateOwner, caller.context == .privateOwner,
            account == caller.account, client == caller.client, resource == caller.resource,
            scope == caller.scope, policyRevision == caller.policyRevision
        else { return false }
        switch (audience, caller.audience) {
        case (.account, .account), (.account, .bot): return true
        case (.bot(let allowed), .bot(let requested)): return allowed == requested
        default: return false
        }
    }
}

@MainActor
protocol RemoteSearchVerifier {
    func authenticatedCaller() throws -> RemoteSearchBinding
    func authenticatedBinding() throws -> RemoteSearchBinding
    func verifiedSyntheticProof(for binding: RemoteSearchBinding, challenge: UUID) throws -> Bool
}

@MainActor
protocol ProtectedSearchApprovals {
    func claimSession(_ session: UUID) throws -> RemoteSearchBinding?
    func isCurrent(_ session: UUID) throws -> Bool
    func sealForCleanRestart(_ binding: RemoteSearchBinding, session: UUID) throws
    func invalidateCurrentDurablyOrLock() throws -> UUID?
    func invalidateDurablyOrLock(_ session: UUID) throws
    func eraseInvalidated(_ session: UUID) throws
}

@MainActor
final class RemoteSearchConsent {
    enum Failure: Error { case denied }

    private enum Phase {
        case off
        case reviewing(UUID, ContinuousClock.Instant)
        case proving(UUID, ContinuousClock.Instant, renewal: Bool)
        case ready(ContinuousClock.Instant)
    }

    private let store: any ProtectedSearchApprovals
    private let verifier: any RemoteSearchVerifier
    private let now: () -> ContinuousClock.Instant
    private let session = UUID()
    private let binding: RemoteSearchBinding
    private var phase = Phase.off
    private var closed = false

    init(
        store: any ProtectedSearchApprovals,
        verifier: any RemoteSearchVerifier,
        selection: RemoteSearchBinding,
        now: @escaping () -> ContinuousClock.Instant = { .now }
    ) {
        self.store = store
        self.verifier = verifier
        self.binding = selection
        self.now = now
    }

    enum Start: Equatable {
        case review(RemoteSearchBinding, UUID)
        case challenge(UUID)
    }

    func start() throws -> Start {
        guard case .off = phase else { try denyRedundantTrigger() }
        return try checked(starting: true) {
            let prior = try store.claimSession(session)
            try validate()
            let nonce = UUID()
            if let prior {
                guard prior == binding else { throw Failure.denied }
                phase = .proving(nonce, now(), renewal: false)
                return .challenge(nonce)
            }
            phase = .reviewing(nonce, now())
            return .review(binding, nonce)
        }
    }

    func approveLocally(_ review: UUID) throws -> UUID {
        guard case .reviewing(review, let issued) = phase else { try denyRedundantTrigger() }
        return try checked {
            guard fresh(issued) else { throw Failure.denied }
            let challenge = UUID()
            phase = .proving(challenge, now(), renewal: false)
            return challenge
        }
    }

    func confirm(_ challenge: UUID) throws {
        guard case .proving(challenge, let issued, _) = phase else {
            try denyRedundantTrigger()
        }
        try checked {
            guard fresh(issued),
                try verifier.verifiedSyntheticProof(for: binding, challenge: challenge),
                fresh(issued)
            else { throw Failure.denied }
            phase = .ready(now())
        }
    }

    func renewProof() throws -> UUID {
        switch phase {
        case .ready(let issued), .proving(_, let issued, renewal: true):
            guard issued.duration(to: now()) >= .seconds(300) else { try denyRedundantTrigger() }
        default:
            try denyRedundantTrigger()
        }
        return try checked {
            let challenge = UUID()
            phase = .proving(challenge, now(), renewal: true)
            return challenge
        }
    }

    func requireConsent() throws {
        try checkStandingConsent()
        guard try binding.permits(verifier.authenticatedCaller()),
            case .ready(let issued) = phase, fresh(issued)
        else { throw Failure.denied }
        try Task.checkCancellation()
    }

    func prepareCleanRestart() throws {
        guard !closed else { throw Failure.denied }
        do {
            try validate()
            guard case .ready = phase else { throw Failure.denied }
            try store.sealForCleanRestart(binding, session: session)
            try validate()
            closed = true
            phase = .off
        } catch {
            try closeSession()
            throw error
        }
    }

    func revoke() throws {
        closed = true
        phase = .off
        if let current = try store.invalidateCurrentDurablyOrLock() {
            try store.eraseInvalidated(current)
        }
    }

    func closeSession() throws {
        closed = true
        phase = .off
        try store.invalidateDurablyOrLock(session)
        try store.eraseInvalidated(session)
    }

    private func denyRedundantTrigger() throws -> Never {
        try checkStandingConsent()
        throw Failure.denied
    }

    private func checkStandingConsent() throws {
        try Task.checkCancellation()
        guard !closed else { throw Failure.denied }
        do {
            try validate()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try closeSession()
            throw error
        }
    }

    private func checked<T>(starting: Bool = false, _ body: () throws -> T) throws -> T {
        guard !closed else { throw Failure.denied }
        do {
            if !starting { try validate() }
            let result = try body()
            try validate()
            return result
        } catch {
            try closeSession()
            throw error
        }
    }

    private func validate() throws {
        try Task.checkCancellation()
        guard binding.context == .privateOwner, binding.audience != .unknown,
            try store.isCurrent(session),
            try verifier.authenticatedBinding() == binding
        else { throw Failure.denied }
        try Task.checkCancellation()
    }

    private func fresh(_ issued: ContinuousClock.Instant) -> Bool {
        (Duration.zero..<Duration.seconds(300)).contains(issued.duration(to: now()))
    }
}
