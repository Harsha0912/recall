import Foundation
import Testing
import os

@testable import RecallServer

@MainActor
struct GrokConnectorSetupTests {
    private typealias Setup = GrokConnectorSetup

    private final class OtherGrant {}

    @MainActor
    private final class Fixture {
        let setup: Setup
        let authority: ScreenAuthority
        var grant: ScreenAuthority.Grant?
        let scope = Setup.Scope(
            account: UUID(),
            bundle: "fixture.notebook",
            since: Date(timeIntervalSince1970: 1_700_000_000)
        )
        var challenge = UUID()
        var hit: Setup.Hit {
            .init(
                kind: "screen",
                startedAt: scope.since,
                snippet: challenge.uuidString.replacingOccurrences(of: "-", with: " ")
            )
        }

        init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
            authority = ScreenAuthority(account: scope.account, now: now)
            setup = Setup(authority: authority)
        }

        func approved() throws -> Setup.Review {
            setup.setOnline(true)
            let review = try #require(setup.beginReview(scope))
            #expect(setup.approve(review) == scope)
            #expect(setup.status == .provisioning)
            grant = try #require(authority.issue(review))
            return review
        }

        func configured() throws -> Setup.Review {
            let review = try approved()
            setup.provisioned(
                review,
                scope: scope,
                grant: grant,
                challenge: challenge,
                at: scope.since
            )
            #expect(setup.status == .configured)
            return review
        }

        func send(_ event: Setup.Evidence, to review: Setup.Review) {
            guard let grant else {
                Issue.record("Missing fixture grant")
                return
            }
            setup.observe(event, for: review, account: scope.account, grant: grant)
        }

        func discover(_ review: Setup.Review) {
            send(.initializedSession, to: review)
            send(.listed(["search"]), to: review)
            #expect(setup.status == .configured)
        }
    }

    @Test func approvalIsExplicitAndBoundToTheDisplayedScope() throws {
        let f = Fixture()
        #expect(f.setup.status == .off)
        #expect(f.setup.beginReview(f.scope) == nil)
        f.setup.setOnline(true)
        let first = try #require(f.setup.beginReview(f.scope))
        #expect(first.scope.until.timeIntervalSince(first.scope.since) == 86_400)
        for detail in ["across your account", "read-only", "retain", "cannot recall", "No audio"] {
            #expect(first.disclosure.contains(detail))
        }
        #expect(!first.disclosure.contains("://"))
        f.setup.provisioned(
            first,
            scope: f.scope,
            grant: f.grant,
            challenge: f.challenge,
            at: f.scope.since
        )
        #expect(f.setup.status == .reviewing)
        #expect(f.setup.disconnect() == nil)
        let second = try #require(f.setup.beginReview(f.scope))
        #expect(f.setup.approve(first) == nil)
        #expect(f.setup.approve(second) == f.scope)
        #expect(f.setup.approve(second) == nil)
        f.grant = try #require(f.authority.issue(second))
        let changed = Setup.Scope(
            account: f.scope.account,
            bundle: "test.other",
            since: f.scope.since
        )
        f.setup.provisioned(
            second,
            scope: changed,
            grant: f.grant,
            challenge: f.challenge,
            at: f.scope.since
        )
        #expect(f.setup.status == .unverified)
    }

    @Test func missingGrantOrOutOfRangeProbeCannotConfigure() throws {
        for missing in [true, false] {
            let f = Fixture()
            let review = try f.approved()
            f.setup.provisioned(
                review,
                scope: f.scope,
                grant: missing ? nil : f.grant,
                challenge: f.challenge,
                at: missing ? f.scope.since : f.scope.until
            )
            #expect(f.setup.status == .unverified)
        }
    }

    @Test func onlyMatchingSearchAfterDiscoveryConnectsUntilExpiry() throws {
        let instant = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let f = Fixture(now: { instant.withLock { $0 } })
        let review = try f.configured()
        f.discover(review)
        let result = Setup.Evidence.search([f.hit])
        f.setup.observe(result, for: review, account: UUID(), grant: try #require(f.grant))
        f.setup.observe(result, for: review, account: f.scope.account, grant: OtherGrant())
        #expect(f.setup.status == .configured)
        f.send(result, to: review)
        #expect(f.setup.status == .connected)
        instant.withLock { $0 += .seconds(300) }
        #expect(f.setup.status == .unverified)
        f.send(result, to: review)
        #expect(f.setup.status == .unverified)
    }

    @Test func setupDoesNotKeepHostAccessAlive() throws {
        let f = Fixture()
        let review = try f.approved()
        var owner: ScreenAuthority.Grant? = f.grant
        f.grant = nil
        weak var observed = owner
        f.setup.provisioned(
            review,
            scope: f.scope,
            grant: owner,
            challenge: f.challenge,
            at: f.scope.since
        )
        let replies: [Setup.Evidence] = [
            .initializedSession, .listed(["search"]), .search([f.hit]),
        ]
        for reply in replies {
            let current = try #require(owner)
            f.setup.observe(reply, for: review, account: f.scope.account, grant: current)
        }
        #expect(f.setup.status == .connected)
        owner = nil
        #expect(observed == nil)
        #expect(f.setup.status == .unverified)
    }

    @Test func incompleteOrUnexpectedRepliesFailClosed() throws {
        for discover in [true, false] {
            let f = Fixture()
            let hit = f.hit
            let events: [Setup.Evidence] =
                discover
                ? [
                    .failed, .search([]), .search([hit, hit]),
                    .search([.init(kind: "audio", startedAt: hit.startedAt, snippet: hit.snippet)]),
                    .search([
                        .init(
                            kind: "screen",
                            startedAt: hit.startedAt.addingTimeInterval(1),
                            snippet: hit.snippet
                        )
                    ]),
                    .search([.init(kind: "screen", startedAt: hit.startedAt, snippet: "different")]
                    ),
                ]
                : [.listed(["search", "other"]), .search([hit])]
            for event in events {
                let review = try f.configured()
                if discover { f.discover(review) } else { f.send(.initializedSession, to: review) }
                f.send(event, to: review)
                f.send(.search([hit]), to: review)
                #expect(f.setup.status == .unverified)
                f.setup.revoked(f.authority.revoke(review))
            }
        }
    }

    @Test func offlineRecoveryNeedsFreshApprovalAndProof() throws {
        let f = Fixture()
        let old = try f.configured()
        f.discover(old)
        f.send(.search([f.hit]), to: old)
        #expect(f.setup.status == .connected)
        f.setup.setOnline(false)
        #expect(f.setup.status == .offline)
        f.setup.setOnline(true)
        #expect(f.setup.status == .unverified)
        #expect(f.setup.pendingDisclosure == old.disclosure)
        #expect(f.setup.beginReview(f.scope) == nil)
        f.setup.revoked(f.authority.revoke(old))
        #expect(f.setup.status == .off)
        #expect(f.setup.pendingDisclosure == nil)
        let oldHit = f.hit
        f.challenge = UUID()
        let fresh = try f.configured()
        f.discover(fresh)
        f.send(.search([oldHit]), to: old)
        f.setup.revoked(f.authority.revoke(old))
        #expect(f.setup.status == .configured)
        f.send(.search([f.hit]), to: fresh)
        #expect(f.setup.status == .connected)
        f.setup.revoked(f.authority.revoke(fresh))
        #expect(f.setup.status == .off)
    }

    @Test func connectivityCannotClearApprovedAccessBeforeAcknowledgment() throws {
        for failed in [true, false] {
            let f = Fixture()
            let unrelated = try Fixture().approved()
            let review = try failed ? f.configured() : f.approved()
            if failed { f.send(.failed, to: review) }
            f.setup.setOnline(false)
            #expect(f.setup.pendingDisclosure == review.disclosure)
            f.setup.setOnline(true)
            f.setup.provisioned(
                review,
                scope: f.scope,
                grant: f.grant,
                challenge: f.challenge,
                at: f.scope.since
            )
            #expect(f.setup.status == .unverified)
            #expect(f.setup.beginReview(f.scope) == nil)
            #expect(f.setup.disconnect() === review)
            f.setup.revoked(f.authority.revoke(unrelated))
            #expect(f.setup.status == .revoking)
            #expect(f.setup.pendingDisclosure == review.disclosure)
            f.setup.revoked(f.authority.revoke(review))
            #expect(f.setup.pendingDisclosure == nil)
            #expect(f.setup.status == .off)
        }
    }

    @Test func disconnectBlocksLateSearchAndReconnectUntilAcknowledged() throws {
        for offline in [true, false] {
            let f = Fixture()
            let review = try f.configured()
            f.discover(review)
            if offline { f.setup.setOnline(false) }
            let pending = try #require(f.setup.disconnect())
            #expect(pending === review)
            f.send(.search([f.hit]), to: review)
            f.setup.setOnline(true)
            #expect(f.setup.status == .revoking)
            #expect(f.setup.disconnect() == nil)
            #expect(f.setup.beginReview(f.scope) == nil)
            f.setup.revoked(f.authority.revoke(pending))
            #expect(f.setup.status == .off)
        }
    }

    @Test func onlyPostApprovalReceiptsFromTheSameHostClearDisclosure() throws {
        let f = Fixture()
        f.setup.setOnline(true)
        #expect(
            f.setup.beginReview(
                .init(account: UUID(), bundle: f.scope.bundle, since: f.scope.since)
            ) == nil
        )
        let review = try #require(f.setup.beginReview(f.scope))
        #expect(f.authority.issue(review) == nil)
        let premature = f.authority.revoke(review)
        try #require(f.setup.approve(review) == f.scope)
        let wrongHost = ScreenAuthority(account: f.scope.account)
        #expect(wrongHost.issue(review) == nil)
        #expect(f.setup.disconnect() === review)
        #expect(f.authority.issue(review) == nil)
        f.setup.revoked(premature)
        f.setup.revoked(wrongHost.revoke(review))
        #expect(f.setup.status == .revoking)
        #expect(f.setup.pendingDisclosure == review.disclosure)
        f.setup.revoked(f.authority.revoke(review))
        #expect(f.setup.status == .off)
    }

    @Test func delayedIssuanceCannotExtendConsent() throws {
        for delay in [299, 300] {
            let instant = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
            let f = Fixture(now: { instant.withLock { $0 } })
            f.setup.setOnline(true)
            let review = try #require(f.setup.beginReview(f.scope))
            try #require(f.setup.approve(review) == f.scope)
            instant.withLock { $0 += .seconds(delay) }
            let grant = f.authority.issue(review)
            #expect((grant != nil) == (delay == 299))
            instant.withLock { $0 += .seconds(300 - delay) }
            f.setup.provisioned(
                review,
                scope: f.scope,
                grant: grant,
                challenge: f.challenge,
                at: f.scope.since
            )
            #expect(f.setup.status == .unverified)
            #expect(f.authority.issue(review) == nil)
        }
    }

    @Test func delayedProvisioningCannotRestoreDisconnectedOrReplacedReview() throws {
        let f = Fixture()
        let old = try f.approved()
        let stale = try #require(f.grant)
        #expect(f.authority.issue(old) == nil)
        #expect(f.setup.disconnect() === old)
        f.setup.provisioned(
            old,
            scope: f.scope,
            grant: stale,
            challenge: f.challenge,
            at: f.scope.since
        )
        #expect(f.setup.status == .revoking)
        let receipt = f.authority.revoke(old)
        f.setup.revoked(receipt)
        let fresh = try f.approved()
        f.setup.provisioned(
            old,
            scope: f.scope,
            grant: stale,
            challenge: f.challenge,
            at: f.scope.since
        )
        f.setup.revoked(receipt)
        #expect(f.setup.status == .provisioning)
        #expect(f.authority.valid(fresh))
        f.setup.provisioned(
            fresh,
            scope: f.scope,
            grant: stale,
            challenge: f.challenge,
            at: f.scope.since
        )
        #expect(f.setup.status == .unverified)
        #expect(!f.authority.valid(fresh))
    }
}
