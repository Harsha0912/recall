import Foundation
import Testing

@testable import RecallServer

private final class HeldSleeps: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [(Duration, CheckedContinuation<Void, Never>)] = []

    func sleep(_ duration: Duration) async {
        await withCheckedContinuation { continuation in
            lock.withLock { held.append((duration, continuation)) }
        }
    }

    func count(_ duration: Duration) -> Int {
        lock.withLock { held.filter { $0.0 == duration }.count }
    }

    func release(_ duration: Duration) -> Bool {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard let index = held.firstIndex(where: { $0.0 == duration }) else { return nil }
            return held.remove(at: index).1
        }
        waiting?.resume()
        return waiting != nil
    }

    func until(_ duration: Duration, count wanted: Int) async -> Bool {
        for _ in 0..<500 {
            if count(duration) >= wanted { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }
}

private struct ExpiryRig {
    let registration = UUID()
    let trust: TestTrust
    let clock = VisualLocks(ContinuousClock.now)
    let events = VisualLocks<[VisualEvent]>([])
    let sleeps = HeldSleeps()
    let limits: VisualLimits
    let gate: VisualGate

    init() {
        trust = TestTrust(owners: [registration: "t3"])
        var limits = VisualLimits()
        limits.check = .seconds(30)
        self.limits = limits
        let clock = clock
        let events = events
        let sleeps = sleeps
        gate = VisualGate(
            trust: trust,
            origin: TestOrigin(),
            locked: { false },
            limits: limits,
            onEvent: { event in events.update { $0.append(event) } },
            clock: { clock.value },
            pause: { await sleeps.sleep($0) }
        )
    }

    var reviewWake: Duration { limits.review + .milliseconds(500) }
    var fetchWake: Duration { limits.fetch + .milliseconds(500) }

    func connect() throws -> VisualConnection {
        try gate.attest(VisualFixture.evidence(registration: registration, observedAt: clock.value))
            .get()
    }

    func ask(on connection: VisualConnection) throws -> VisualPending {
        let reservation = try #require(gate.reserve(on: connection))
        return try #require(
            gate.request(
                .instant(Date().addingTimeInterval(-60)),
                display: nil,
                candidates: [7],
                reservation: reservation
            )
        )
    }

    func advance(to offset: Duration, from start: ContinuousClock.Instant) {
        clock.update { $0 = start + offset }
    }

    func statuses(_ attempt: UUID) -> [VisualAttemptStatus] {
        events.value.compactMap { event in
            guard case .changed(attempt, let status, _) = event else { return nil }
            return status
        }
    }

    func eventually(_ wanted: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if wanted() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    func quietly() async {
        try? await Task.sleep(for: .milliseconds(100))
    }
}

struct MCPVisualReviewExpiryTests {
    @Test func anIdleReviewExpiresOnItsOwnAndAnOldTimerNeverClosesANewerReview() async throws {
        let rig = ExpiryRig()
        let start = rig.clock.value
        let connection = try rig.connect()
        let first = try rig.ask(on: connection)
        #expect(await rig.sleeps.until(rig.reviewWake, count: 1))

        rig.advance(to: .seconds(50), from: start)
        let second = try rig.ask(on: connection)
        #expect(await rig.sleeps.until(rig.reviewWake, count: 2))
        #expect(await rig.eventually { rig.statuses(first.attempt) == [.cancelled] })

        rig.advance(to: rig.reviewWake, from: start)
        #expect(rig.sleeps.release(rig.reviewWake))
        await rig.quietly()
        #expect(rig.statuses(second.attempt).isEmpty)
        #expect(rig.statuses(first.attempt) == [.cancelled])

        rig.advance(to: .seconds(50) + rig.reviewWake, from: start)
        #expect(rig.sleeps.release(rig.reviewWake))
        #expect(await rig.eventually { rig.statuses(second.attempt) == [.expired] })
        #expect(rig.gate.awaitingReview.isEmpty)
        #expect(rig.gate.outcomes[connection.recipient.session]?.status == .expired)
    }

    @Test func anApprovedFetchThatIsNeverCollectedExpiresWithoutBeingSent() async throws {
        let rig = ExpiryRig()
        let start = rig.clock.value
        let connection = try rig.connect()
        let pending = try rig.ask(on: connection)
        let still = VisualApprovedStill(
            frameID: 7,
            displayID: 1,
            capturedAt: Date().addingTimeInterval(-61),
            sha256: String(repeating: "a", count: 64)
        )
        let outcome = rig.gate.approve(
            attempt: pending.attempt,
            submission: UUID(),
            recipient: pending.recipient,
            stills: [still]
        )
        guard case .recorded = outcome else {
            Issue.record("not recorded")
            return
        }
        #expect(await rig.sleeps.until(rig.fetchWake, count: 1))
        rig.advance(to: rig.fetchWake, from: start)
        #expect(rig.sleeps.release(rig.fetchWake))
        #expect(await rig.eventually { rig.statuses(pending.attempt) == [.approved, .expired] })
        #expect(!rig.statuses(pending.attempt).contains(.sending))
        #expect(!rig.statuses(pending.attempt).contains(.delivered))
    }

    @Test func endedReviewsStayQuietWhenTheirTimerFires() async throws {
        let rig = ExpiryRig()
        let start = rig.clock.value
        let declined = try rig.ask(on: try rig.connect())
        rig.gate.decline(attempt: declined.attempt)
        let leaving = try rig.connect()
        let dropped = try rig.ask(on: leaving)
        rig.gate.disconnect(leaving)
        #expect(await rig.sleeps.until(rig.reviewWake, count: 2))
        await rig.quietly()
        let before = rig.events.value.count
        rig.advance(to: rig.reviewWake, from: start)
        #expect(rig.sleeps.release(rig.reviewWake))
        #expect(rig.sleeps.release(rig.reviewWake))
        await rig.quietly()
        #expect(rig.events.value.count == before)
        #expect(rig.statuses(declined.attempt) == [.declined])
        #expect(rig.statuses(dropped.attempt) == [.disconnected])
    }

    @Test func theTestCardAndAReviewKeepTheirOwnTimers() async throws {
        let rig = ExpiryRig()
        let start = rig.clock.value
        let connection = try rig.connect()
        rig.trust.access.update { $0 = .full(UUID()) }
        #expect(rig.gate.issueCheck("123456", on: connection) == .issued)
        let cardWake = rig.limits.check + .milliseconds(500)
        #expect(await rig.sleeps.until(cardWake, count: 1))
        rig.trust.access.update { $0 = .review }
        let review = try rig.ask(on: connection)
        #expect(await rig.sleeps.until(rig.reviewWake, count: 1))

        rig.advance(to: cardWake, from: start)
        #expect(rig.sleeps.release(cardWake))
        await rig.quietly()
        #expect(rig.statuses(review.attempt).isEmpty)
        guard case .expired = rig.gate.checkResults[connection.recipient.session] else {
            Issue.record("card not expired")
            return
        }

        rig.advance(to: rig.reviewWake, from: start)
        #expect(rig.sleeps.release(rig.reviewWake))
        #expect(await rig.eventually { rig.statuses(review.attempt) == [.expired] })
    }
}
