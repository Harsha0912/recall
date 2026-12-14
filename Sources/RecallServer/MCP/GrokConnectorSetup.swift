import Foundation
import os

final class ScreenAuthority: Sendable {
    typealias Review = GrokConnectorSetup.Review

    final class Grant: Sendable {
        let review: Review
        fileprivate init(_ review: Review) { self.review = review }
    }

    struct Revocation: Sendable {
        fileprivate let issuer: ScreenAuthority
        fileprivate let review: Review?
    }

    private struct State: Sendable {
        var review: Review?
        var deadline: ContinuousClock.Instant?
        var issued = false
    }

    let account: UUID
    let now: @Sendable () -> ContinuousClock.Instant
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(account: UUID, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.account = account
        self.now = now
    }

    fileprivate func approve(_ review: Review) {
        let deadline = now() + .seconds(300)
        state.withLock { value in
            review.approved.withLock { $0 = true }
            value = State(review: review, deadline: deadline)
        }
    }

    func issue(_ review: Review) -> Grant? {
        let instant = now()
        return state.withLock { value in
            guard value.review === review, !value.issued,
                let deadline = value.deadline, instant < deadline
            else { return nil }
            value.issued = true
            return Grant(review)
        }
    }

    func valid(_ review: Review) -> Bool {
        let instant = now()
        return state.withLock { value in
            guard value.review === review, let deadline = value.deadline else { return false }
            return instant < deadline
        }
    }

    fileprivate func invalidate(_ review: Review) {
        state.withLock { if $0.review === review { $0 = State() } }
    }

    func reset() { state.withLock { $0 = State() } }

    func revoke(_ review: Review) -> Revocation {
        state.withLock { value in
            if value.review === review { value = State() }
            let approved = review.approved.withLock { $0 }
            return Revocation(issuer: self, review: approved ? review : nil)
        }
    }
}

@MainActor
final class GrokConnectorSetup {
    struct Scope: Equatable, Sendable {
        let account: UUID
        let bundle: String
        let since: Date

        var until: Date { since.addingTimeInterval(86_400) }
    }

    final class Review: Sendable {
        let scope: Scope
        fileprivate let approved = OSAllocatedUnfairLock(initialState: false)
        let disclosure = """
            Grok Bot may share this connection across your account. For fixture.notebook and \
            24 hours of history, allow ten read-only searches over five minutes. The verification search counts toward this limit. Each may \
            send up to three screen excerpts (160 bytes each) with timestamps, such as \
            “Draft ready” at 09:00. The gateway and provider may see and retain searches \
            and results. Hosting may cost extra. No audio or write access. \
            Disconnecting cannot recall shared text. Recordings, the database and recording \
            controls stay on this Mac.
            """

        fileprivate init(_ scope: Scope) { self.scope = scope }
    }

    enum Status: Equatable {
        case off, reviewing, provisioning, configured, connected, offline, unverified, revoking

        var guidance: String {
            switch self {
            case .off: "This setup has no active grant. Other connections may still have access."
            case .reviewing: "Check the account, app and dates before approving this connection."
            case .provisioning: "Waiting for the host to grant access for this review."
            case .configured:
                "This connection needs a test search. In Connect apps, choose Add a custom connector and authenticate separately."
            case .connected:
                "The test search for this connection returned the expected screen result."
            case .offline:
                "This setup is offline. If you approved access, confirm revocation before trying again."
            case .unverified:
                "This connection could not be verified. Disconnect it before retrying."
            case .revoking: "Waiting for the host to confirm revocation for this review."
            }
        }
    }

    struct Hit: Equatable {
        let kind: String
        let startedAt: Date
        let snippet: String
    }

    enum Evidence {
        case initializedSession
        case listed([String])
        case search([Hit])
        case failed
    }

    private enum Step { case initialize, list, search, verified }
    private var step = Step.initialize
    private var phase = Status.off
    private var online = false
    private var review: Review?
    private weak var grant: ScreenAuthority.Grant?
    private var probe: Hit?
    private let authority: ScreenAuthority

    init(authority: ScreenAuthority) {
        self.authority = authority
    }

    var status: Status {
        if phase == .provisioning || phase == .configured || phase == .connected {
            guard let review, authority.valid(review), phase == .provisioning || grant != nil
            else { return .unverified }
        }
        return phase
    }

    var pendingDisclosure: String? { review?.disclosure }

    func setOnline(_ available: Bool) {
        online = available
        guard phase != .revoking else { return }
        if !available {
            if phase == .reviewing { review = nil }
            invalidate()
            phase = .offline
        } else if phase == .offline {
            phase = review == nil ? .off : .unverified
        }
    }

    func beginReview(_ scope: Scope) -> Review? {
        guard online, phase == .off, scope.account == authority.account,
            scope.bundle == "fixture.notebook",
            scope.since.timeIntervalSince1970.isFinite, scope.until > scope.since
        else { return nil }
        let next = Review(scope)
        review = next
        phase = .reviewing
        return next
    }

    func approve(_ shown: Review) -> Scope? {
        guard phase == .reviewing, shown === review else { return nil }
        authority.approve(shown)
        phase = .provisioning
        return shown.scope
    }

    func provisioned(
        _ shown: Review,
        scope: Scope,
        grant: ScreenAuthority.Grant?,
        challenge: UUID,
        at: Date
    ) {
        guard shown === review, status == .provisioning else { return }
        guard scope == shown.scope, let grant, grant.review === shown, scope.since <= at,
            at < scope.until,
            at.timeIntervalSince1970.rounded(.down) == at.timeIntervalSince1970
        else {
            authority.invalidate(shown)
            phase = .unverified
            return
        }
        self.grant = grant
        probe = Hit(
            kind: "screen",
            startedAt: at,
            snippet: challenge.uuidString.replacingOccurrences(of: "-", with: " ")
        )
        phase = .configured
    }

    func observe(_ event: Evidence, for shown: Review, account: UUID, grant: AnyObject) {
        guard shown === review, self.grant === grant, account == shown.scope.account,
            status == .configured || status == .connected
        else { return }
        switch (step, event) {
        case (.initialize, .initializedSession): step = .list
        case (.list, .listed(let tools)) where tools == ["search"]: step = .search
        case (.search, .search(let hits)) where hits.count == 1 && hits.first == probe:
            step = .verified
            phase = .connected
        default: authority.invalidate(shown); phase = .unverified
        }
    }

    @discardableResult
    func disconnect() -> Review? {
        guard phase != .revoking, let pending = review else { return nil }
        if phase == .reviewing {
            review = nil
            phase = .off
            return nil
        }
        phase = .revoking
        invalidate()
        return pending
    }

    func revoked(_ receipt: ScreenAuthority.Revocation) {
        guard receipt.issuer === authority, let acknowledged = receipt.review,
            review === acknowledged, phase != .reviewing
        else {
            return
        }
        review = nil
        invalidate()
        phase = online ? .off : .offline
    }

    private func invalidate() {
        if let review { authority.invalidate(review) }
        grant = nil
        probe = nil
        step = .initialize
    }
}
