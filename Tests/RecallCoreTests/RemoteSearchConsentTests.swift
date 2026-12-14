import Foundation
import Testing

@testable import RecallCore

@MainActor
private final class ConsentLab: ProtectedSearchApprovals, RemoteSearchVerifier {
    typealias Binding = RemoteSearchBinding
    var account = UUID()
    var client = UUID()
    var resource = UUID()
    var audience = Binding.Audience.bot(UUID())
    var context = Binding.Context.privateOwner
    var policy = UUID()
    var time = ContinuousClock.now
    var callerDelay = Duration.zero
    var session: UUID?
    var sealed: (UUID, Binding)?
    var caller: Binding?
    let generation = UUID()
    let defaultBot = UUID()
    var proof: UUID?
    var protected = true
    var failSeal = false
    var failErase = false

    var binding: Binding {
        Binding(
            account: account,
            client: client,
            resource: resource,
            audience: audience,
            scope: .onDemandRetainedScreenTextAndTranscriptSearch,
            policyRevision: policy,
            context: context
        )
    }

    func make() -> RemoteSearchConsent {
        RemoteSearchConsent(store: self, verifier: self, selection: binding, now: { self.time })
    }

    func claimSession(_ id: UUID) throws -> Binding? {
        let previous = sealed
        sealed = nil
        let valid = previous?.0 == session
        session = id
        guard protected else { throw RemoteSearchConsent.Failure.denied }
        return valid ? previous?.1 : nil
    }

    func isCurrent(_ id: UUID) throws -> Bool {
        protected && session == id
    }

    func sealForCleanRestart(_ binding: Binding, session id: UUID) throws {
        guard try isCurrent(id) else { throw RemoteSearchConsent.Failure.denied }
        sealed = (id, binding)
        if failSeal { throw RemoteSearchConsent.Failure.denied }
    }

    func invalidateCurrentDurablyOrLock() -> UUID? {
        defer { session = nil }
        return session
    }

    func invalidateDurablyOrLock(_ id: UUID) {
        if session == id { session = nil }
    }

    func eraseInvalidated(_ id: UUID) throws {
        if failErase { throw RemoteSearchConsent.Failure.denied }
        if sealed?.0 == id { sealed = nil }
    }

    func authenticatedCaller(for channel: ObjectIdentifier) throws -> (
        binding: Binding, generation: UUID
    ) {
        guard channel == ObjectIdentifier(self) else { throw RemoteSearchConsent.Failure.denied }
        time += callerDelay
        if let caller { return (caller, generation) }
        let invocation = Binding(
            account: account,
            client: client,
            resource: resource,
            audience: audience == .account ? .bot(defaultBot) : audience,
            scope: binding.scope,
            policyRevision: policy,
            context: context
        )
        return (invocation, generation)
    }

    func requireConsent(_ consent: RemoteSearchConsent) throws {
        _ = try consent.verifiedCaller(for: ObjectIdentifier(self))
    }
    func authenticatedBinding() throws -> Binding { binding }

    func verifiedSyntheticProof(for binding: Binding, challenge: UUID) throws -> Bool {
        self.binding == binding && proof == challenge
    }

    func approve(_ consent: RemoteSearchConsent) throws -> UUID {
        guard case .review(let plan, let nonce) = try consent.start(), plan == binding else {
            throw RemoteSearchConsent.Failure.denied
        }
        return try consent.approveLocally(nonce)
    }

    func ready() throws -> RemoteSearchConsent {
        let consent = make()
        let challenge = try approve(consent)
        proof = challenge
        try consent.confirm(challenge)
        try requireConsent(consent)
        return consent
    }
}

@MainActor
@Test func remoteConsentCleanRestartRequiresFreshProof() throws {
    let lab = ConsentLab()
    let first = try lab.ready()
    try first.prepareCleanRestart()
    #expect(throws: (any Error).self) { try lab.requireConsent(first) }
    let second = lab.make()
    guard case .challenge(let challenge) = try second.start() else {
        Issue.record("Expected a fresh challenge")
        return
    }
    #expect(challenge != lab.proof)
    lab.proof = challenge
    try second.confirm(challenge)
    try lab.requireConsent(second)
    let next = lab.make()
    _ = try lab.approve(next)
    #expect(throws: (any Error).self) { try lab.requireConsent(second) }
    #expect(throws: (any Error).self) { try lab.requireConsent(next) }
}

@MainActor
@Test func remoteConsentRejectsStaleReviewAndProof() throws {
    let lab = ConsentLab()
    let first = lab.make()
    guard case .review(_, let review) = try first.start() else {
        Issue.record("Expected local review")
        return
    }
    lab.time = lab.time.advanced(by: .seconds(300))
    #expect(throws: (any Error).self) { try first.approveLocally(review) }
    let second = lab.make()
    let challenge = try lab.approve(second)
    lab.proof = challenge
    lab.time = lab.time.advanced(by: .seconds(300))
    #expect(throws: (any Error).self) { try second.confirm(challenge) }
    let third = lab.make()
    let fresh = try lab.approve(third)
    #expect(throws: (any Error).self) { try third.confirm(fresh) }
    lab.proof = fresh
    #expect(throws: (any Error).self) { try third.confirm(fresh) }
}

@MainActor
@Test func remoteConsentRequiresExactVerifiedScope() throws {
    let lab = ConsentLab()
    let selected = lab.make()
    lab.audience = .account
    #expect(throws: (any Error).self) { try selected.start() }
    lab.audience = .unknown
    #expect(throws: (any Error).self) { try lab.make().start() }
    lab.audience = .bot(UUID())
    let changes: [() -> Void] = [
        { lab.account = UUID() }, { lab.client = UUID() }, { lab.resource = UUID() },
        { lab.policy = UUID() }, { lab.audience = .bot(UUID()) }, { lab.audience = .account },
        { lab.protected = false },
    ]
    for change in changes {
        let consent = try lab.ready()
        lab.caller = lab.binding
        change()
        #expect(throws: (any Error).self) { try lab.requireConsent(consent) }
        lab.caller = nil
        #expect(lab.session == nil)
    }
}

@MainActor
@Test func remoteConsentRejectsChangedOrUnprotectedRestart() throws {
    let lab = ConsentLab()
    try lab.ready().prepareCleanRestart()
    lab.audience = .account
    #expect(throws: (any Error).self) { try lab.make().start() }
    try lab.ready().prepareCleanRestart()
    lab.protected = false
    #expect(throws: (any Error).self) { try lab.make().start() }
    lab.protected = true
    _ = try lab.approve(lab.make())
}

@MainActor
@Test(arguments: [false, true])
func remoteConsentRevocationSurvivesFailedWrites(failedSeal: Bool) throws {
    let lab = ConsentLab()
    let consent = try lab.ready()
    lab.failSeal = failedSeal
    lab.failErase = true
    if failedSeal {
        #expect(throws: (any Error).self) { try consent.prepareCleanRestart() }
    } else {
        try consent.prepareCleanRestart()
        #expect(throws: (any Error).self) { try consent.revoke() }
    }
    #expect(lab.sealed != nil)
    #expect(throws: (any Error).self) { try lab.requireConsent(consent) }
    lab.failErase = false
    let replacement = try lab.ready()
    try consent.closeSession()
    try lab.requireConsent(replacement)
}

@MainActor
@Test func remoteConsentCancellationConsumesRestart() async throws {
    let lab = ConsentLab()
    try lab.ready().prepareCleanRestart()
    let next = lab.make()
    let task = Task { @MainActor in
        withUnsafeCurrentTask { $0?.cancel() }
        return try next.start()
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    _ = try lab.approve(lab.make())
}

@MainActor
@Test func remoteConsentRejectsSupersededReviewAndExpiredSession() throws {
    let lab = ConsentLab()
    let first = lab.make()
    guard case .review(_, let review) = try first.start() else {
        Issue.record("Expected local review")
        return
    }
    let second = lab.make()
    _ = try second.start()
    #expect(throws: (any Error).self) { try first.approveLocally(review) }
    #expect(throws: (any Error).self) { try second.approveLocally(review) }
    let active = try lab.ready()
    lab.time = lab.time.advanced(by: .seconds(300))
    #expect(throws: (any Error).self) { try lab.requireConsent(active) }
    try active.prepareCleanRestart()
    let next = lab.make()
    guard case .challenge(let proof) = try next.start() else {
        Issue.record("Expected standing approval")
        return
    }
    #expect(throws: (any Error).self) { try lab.requireConsent(next) }
    lab.proof = proof
    try next.confirm(proof)
    try lab.requireConsent(next)
}

@MainActor
@Test func remoteConsentExpiresDuringCallerVerification() throws {
    let lab = ConsentLab()
    let active = try lab.ready()
    lab.callerDelay = .seconds(300)
    #expect(throws: RemoteSearchConsent.Failure.denied) { try lab.requireConsent(active) }
}

@MainActor
@Test func remoteConsentRenewsOnlyWithFreshProof() throws {
    let lab = ConsentLab()
    let active = try lab.ready()
    for _ in 0..<2 {
        lab.time = lab.time.advanced(by: .seconds(299))
        try lab.requireConsent(active)
        lab.time = lab.time.advanced(by: .seconds(1))
        #expect(throws: (any Error).self) { try lab.requireConsent(active) }
        let next = try active.renewProof()
        #expect(next != lab.proof)
        #expect(throws: (any Error).self) { try lab.requireConsent(active) }
        lab.proof = next
        try active.confirm(next)
        try lab.requireConsent(active)
    }
}

@MainActor
@Test(arguments: [false, true])
func remoteConsentFailedRenewalNeedsReview(cancelled: Bool) async throws {
    let lab = ConsentLab()
    let active = try lab.ready()
    lab.time = lab.time.advanced(by: .seconds(301))
    let challenge = try active.renewProof()
    if cancelled {
        lab.proof = challenge
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            try active.confirm(challenge)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    } else {
        #expect(throws: (any Error).self) { try active.confirm(challenge) }
    }
    #expect(lab.session == nil)
    #expect(throws: (any Error).self) { try lab.requireConsent(active) }
    _ = try lab.approve(lab.make())
}

@MainActor
@Test func remoteConsentRequestDenialDoesNotRevoke() async throws {
    let lab = ConsentLab()
    let active = try lab.ready()
    let task = Task { @MainActor in
        withUnsafeCurrentTask { $0?.cancel() }
        try lab.requireConsent(active)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    try lab.requireConsent(active)
    lab.caller = ConsentLab().binding
    #expect(throws: (any Error).self) { try lab.requireConsent(active) }
    lab.caller = nil
    try lab.requireConsent(active)
}

@MainActor
@Test func remoteConsentUserRevokeTargetsReplacement() throws {
    let lab = ConsentLab()
    let first = try lab.ready()
    try first.prepareCleanRestart()
    let next = lab.make()
    guard case .challenge(let challenge) = try next.start() else {
        Issue.record("Expected clean restart")
        return
    }
    lab.proof = challenge
    try next.confirm(challenge)
    try first.closeSession()
    try lab.requireConsent(next)
    lab.failErase = true
    #expect(throws: (any Error).self) { try first.revoke() }
    #expect(lab.session == nil)
    #expect(throws: (any Error).self) { try lab.requireConsent(next) }
    lab.failErase = false
    _ = try lab.approve(lab.make())
}

@MainActor
@Test func remoteConsentRenewalRejectsChangedPolicy() throws {
    let lab = ConsentLab()
    let active = try lab.ready()
    lab.time = lab.time.advanced(by: .seconds(300))
    let challenge = try active.renewProof()
    lab.proof = challenge
    let original = lab.policy
    lab.policy = UUID()
    #expect(throws: (any Error).self) { try active.confirm(challenge) }
    lab.policy = original
    #expect(throws: (any Error).self) { try lab.requireConsent(active) }
    _ = try lab.approve(lab.make())
}

@MainActor
@Test func remoteConsentRedundantTriggersPreserveOnlyTheCurrentProof() throws {
    let lab = ConsentLab()
    let active = try lab.ready()
    let original = try #require(lab.proof)
    let owner = try #require(lab.session)
    lab.time = lab.time.advanced(by: .seconds(299))
    #expect(throws: RemoteSearchConsent.Failure.denied) { try active.renewProof() }
    #expect(throws: RemoteSearchConsent.Failure.denied) { try active.confirm(original) }
    try lab.requireConsent(active)
    lab.time = lab.time.advanced(by: .seconds(1))
    #expect(throws: RemoteSearchConsent.Failure.denied) { try lab.requireConsent(active) }
    let pending = try active.renewProof()
    #expect(throws: RemoteSearchConsent.Failure.denied) { try active.renewProof() }
    #expect(throws: RemoteSearchConsent.Failure.denied) { try active.confirm(original) }
    #expect(throws: RemoteSearchConsent.Failure.denied) { try lab.requireConsent(active) }
    lab.proof = pending
    try active.confirm(pending)
    #expect(throws: RemoteSearchConsent.Failure.denied) { try active.confirm(pending) }
    #expect(throws: RemoteSearchConsent.Failure.denied) { try active.confirm(original) }
    #expect(lab.session == owner)
    try lab.requireConsent(active)
}

@MainActor
@Test func remoteConsentRedundantTriggersStillCheckStandingAuthority() throws {
    let lab = ConsentLab()
    let active = try lab.ready()
    let old = try #require(lab.proof)
    lab.client = UUID()
    #expect(throws: (any Error).self) { try active.confirm(old) }
    #expect(lab.session == nil)

    let next = try lab.ready()
    lab.time = lab.time.advanced(by: .seconds(300))
    let pending = try next.renewProof()
    lab.protected = false
    #expect(throws: (any Error).self) { try next.renewProof() }
    #expect(lab.session == nil)
    lab.protected = true
    lab.proof = pending
    #expect(throws: (any Error).self) { try next.confirm(pending) }

    let last = try lab.ready()
    _ = lab.invalidateCurrentDurablyOrLock()
    #expect(throws: (any Error).self) { try last.renewProof() }
    #expect(throws: (any Error).self) { try lab.requireConsent(last) }
}

@MainActor
@Test func remoteConsentRepeatedReviewDoesNotReplacePendingChallenge() throws {
    let lab = ConsentLab()
    let consent = lab.make()
    guard case .review(_, let review) = try consent.start() else {
        Issue.record("Expected local review")
        return
    }
    #expect(throws: RemoteSearchConsent.Failure.denied) { try consent.start() }
    let challenge = try consent.approveLocally(review)
    #expect(throws: RemoteSearchConsent.Failure.denied) { try consent.approveLocally(review) }
    lab.proof = challenge
    try consent.confirm(challenge)
    try lab.requireConsent(consent)
}

@MainActor
@Test func remoteConsentMissingRenewalCanRetryOnlyAfterExpiry() throws {
    let lab = ConsentLab()
    let active = try lab.ready()
    let owner = try #require(lab.session)
    lab.time = lab.time.advanced(by: .seconds(300))
    let missing = try active.renewProof()
    lab.time = lab.time.advanced(by: .seconds(299))
    #expect(throws: RemoteSearchConsent.Failure.denied) { try active.renewProof() }
    #expect(throws: RemoteSearchConsent.Failure.denied) { try lab.requireConsent(active) }
    lab.time = lab.time.advanced(by: .seconds(1))
    let replacement = try active.renewProof()
    #expect(replacement != missing)
    #expect(lab.session == owner)
    lab.proof = missing
    #expect(throws: RemoteSearchConsent.Failure.denied) { try active.confirm(missing) }
    #expect(throws: RemoteSearchConsent.Failure.denied) { try lab.requireConsent(active) }
    lab.proof = replacement
    try active.confirm(replacement)
    try lab.requireConsent(active)
}

@MainActor
@Test(arguments: [false, true])
func remoteConsentMissingFirstProofCannotRetry(restarted: Bool) throws {
    let lab = ConsentLab()
    if restarted { try lab.ready().prepareCleanRestart() }
    let active = lab.make()
    let challenge: UUID
    if restarted {
        guard case .challenge(let nonce) = try active.start() else {
            Issue.record("Expected restart challenge")
            return
        }
        challenge = nonce
    } else {
        challenge = try lab.approve(active)
    }
    lab.time = lab.time.advanced(by: .seconds(300))
    #expect(throws: RemoteSearchConsent.Failure.denied) { try active.renewProof() }
    lab.proof = challenge
    #expect(throws: RemoteSearchConsent.Failure.denied) { try active.confirm(challenge) }
    #expect(lab.session == nil)
    #expect(throws: RemoteSearchConsent.Failure.denied) { try lab.requireConsent(active) }
}

@MainActor
@Test func remoteConsentMissingRenewalStillRequiresAuthority() throws {
    let lab = ConsentLab()
    let changes: [() -> Void] = [
        { lab.policy = UUID() }, { lab.audience = .account },
        { _ = lab.invalidateCurrentDurablyOrLock() }, { lab.protected = false },
    ]
    for change in changes {
        let active = try lab.ready()
        lab.time = lab.time.advanced(by: .seconds(300))
        _ = try active.renewProof()
        lab.time = lab.time.advanced(by: .seconds(300))
        change()
        #expect(throws: RemoteSearchConsent.Failure.denied) { try active.renewProof() }
        #expect(lab.session == nil)
        #expect(throws: RemoteSearchConsent.Failure.denied) { try lab.requireConsent(active) }
    }
}

@MainActor
@Test func remoteConsentExpiredCallbackBeforeRetryClosesSession() throws {
    let lab = ConsentLab()
    let active = try lab.ready()
    lab.time = lab.time.advanced(by: .seconds(300))
    let late = try active.renewProof()
    lab.time = lab.time.advanced(by: .seconds(300))
    lab.proof = late
    #expect(throws: RemoteSearchConsent.Failure.denied) { try active.confirm(late) }
    #expect(lab.session == nil)
    #expect(throws: RemoteSearchConsent.Failure.denied) { try active.renewProof() }
}

@MainActor
@Test func remoteConsentPrivateAccountAcceptsOnlyOwnedBots() throws {
    let lab = ConsentLab()
    lab.audience = .account
    let active = try lab.ready()
    let caller = ConsentLab()
    caller.client = lab.client
    caller.resource = lab.resource
    caller.policy = lab.policy
    lab.caller = caller.binding
    #expect(throws: RemoteSearchConsent.Failure.denied) { try lab.requireConsent(active) }
    caller.account = lab.account
    for audience in [RemoteSearchBinding.Audience.bot(UUID()), .bot(UUID())] {
        caller.audience = audience
        caller.context = .privateOwner
        lab.caller = caller.binding
        try lab.requireConsent(active)
        for context in [RemoteSearchBinding.Context.shared, .team, .unknown] {
            caller.context = context
            lab.caller = caller.binding
            #expect(throws: RemoteSearchConsent.Failure.denied) { try lab.requireConsent(active) }
            #expect(throws: RemoteSearchConsent.Failure.denied) { try caller.make().start() }
        }
    }
    caller.context = .privateOwner
    for audience in [RemoteSearchBinding.Audience.unknown, .account] {
        caller.audience = audience
        lab.caller = caller.binding
        #expect(throws: RemoteSearchConsent.Failure.denied) { try lab.requireConsent(active) }
    }
}

@MainActor
private func withApprovalDirectory(_ test: (URL) throws -> Void) throws {
    let manager = FileManager.default
    let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try manager.createDirectory(
        at: directory,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    defer { try? manager.removeItem(at: directory) }
    try test(directory)
}

@MainActor
@Test func remoteConsentDiskRestartAndRevocation() throws {
    try withApprovalDirectory { directory in
        let lab = ConsentLab()
        lab.audience = .account
        @MainActor func open() -> RemoteSearchConsent {
            RemoteSearchConsent(
                store: SyntheticSearchApprovals(directory: directory),
                verifier: lab,
                selection: lab.binding
            )
        }
        let first = open()
        lab.proof = try lab.approve(first)
        try first.confirm(try #require(lab.proof))
        try first.prepareCleanRestart()
        let second = open()
        guard case .challenge(let fresh) = try second.start() else {
            Issue.record("Expected a single-use restart")
            return
        }
        #expect(fresh != lab.proof)
        #expect(throws: RemoteSearchConsent.Failure.denied) { try lab.requireConsent(second) }
        lab.proof = fresh
        try second.confirm(fresh)
        try first.closeSession()
        try lab.requireConsent(second)
        try second.prepareCleanRestart()
        try open().revoke()
        try open().revoke()
        let third = open()
        _ = try lab.approve(third)
        #expect(throws: RemoteSearchConsent.Failure.denied) { try lab.requireConsent(third) }
    }
}

@MainActor
@Test func remoteConsentDiskRejectsStaleOrDamagedApproval() throws {
    try withApprovalDirectory { directory in
        let lab = ConsentLab()
        @MainActor func open() -> RemoteSearchConsent {
            RemoteSearchConsent(
                store: SyntheticSearchApprovals(directory: directory),
                verifier: lab,
                selection: lab.binding
            )
        }
        let first = open()
        let challenge = try lab.approve(first)
        lab.proof = challenge
        try first.confirm(challenge)
        try first.prepareCleanRestart()
        lab.policy = UUID()
        #expect(throws: RemoteSearchConsent.Failure.denied) { try open().start() }
        let current = open()
        _ = try lab.approve(current)
        let manager = FileManager.default
        let files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let file = try #require(files.first)
        try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        #expect(throws: RemoteSearchConsent.Failure.denied) { try open().start() }
        try Data("invalid".utf8).write(to: file)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(throws: (any Error).self) { try open().start() }
        try open().revoke()
        _ = try lab.approve(open())
    }
}

@MainActor
private final class SyntheticSearchApprovals: ProtectedSearchApprovals {
    private struct Record: Codable {
        let session: UUID
        let restart: RemoteSearchBinding?
    }

    private let directory: URL
    private var file: URL { directory.appendingPathComponent("synthetic-approval-v1.json") }

    init(directory: URL) {
        self.directory = directory
    }

    func claimSession(_ session: UUID) throws -> RemoteSearchBinding? {
        let prior = try read()
        try write(Record(session: session, restart: nil))
        return prior?.restart
    }

    func isCurrent(_ session: UUID) throws -> Bool {
        try read()?.session == session
    }

    func sealForCleanRestart(_ binding: RemoteSearchBinding, session: UUID) throws {
        guard try isCurrent(session) else { throw RemoteSearchConsent.Failure.denied }
        try write(Record(session: session, restart: binding))
    }

    func invalidateCurrentDurablyOrLock() throws -> UUID? {
        try checkDirectory()
        guard unlink(file.path) == 0 || errno == ENOENT else {
            throw RemoteSearchConsent.Failure.denied
        }
        return nil
    }

    func invalidateDurablyOrLock(_ session: UUID) throws {
        if try isCurrent(session) { _ = try invalidateCurrentDurablyOrLock() }
    }

    func eraseInvalidated(_ session: UUID) throws {}

    private func checkDirectory() throws {
        guard directory.isFileURL else { throw RemoteSearchConsent.Failure.denied }
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
            attributes[.ownerAccountID] as? UInt32 == geteuid(),
            attributes[.posixPermissions] as? Int == 0o700
        else { throw RemoteSearchConsent.Failure.denied }
    }

    private func read() throws -> Record? {
        try checkDirectory()
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
            attributes[.ownerAccountID] as? UInt32 == geteuid(),
            attributes[.posixPermissions] as? Int == 0o600,
            let size = attributes[.size] as? Int, size <= 4096
        else { throw RemoteSearchConsent.Failure.denied }
        return try JSONDecoder().decode(Record.self, from: Data(contentsOf: file))
    }

    private func write(_ record: Record) throws {
        let data = try JSONEncoder().encode(record)
        let temporary = directory.appendingPathComponent(UUID().uuidString)
        try data.write(to: temporary, options: .withoutOverwriting)
        defer { _ = unlink(temporary.path) }
        guard chmod(temporary.path, 0o600) == 0, rename(temporary.path, file.path) == 0 else {
            throw RemoteSearchConsent.Failure.denied
        }
    }
}
