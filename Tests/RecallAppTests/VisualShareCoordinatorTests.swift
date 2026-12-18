import CoreGraphics
import CryptoKit
import Foundation
import RecallKit
import Testing

@testable import RecallApp
@testable import RecallServer

final class VisualTestGate: VisualGating, @unchecked Sendable {
    struct Attempt {
        var pending: VisualPending
        var status: VisualAttemptStatus
        var submission: UUID?
        var stills: [VisualApprovedStill] = []
    }

    private let lock = NSLock()
    private var attempts: [UUID: Attempt] = [:]
    private var spent: Set<UUID> = []
    var locked = false
    private(set) var approved:
        [(attempt: UUID, recipient: VisualRecipient, stills: [VisualApprovedStill])] = []
    private(set) var declines: [UUID] = []
    private(set) var revokes: [UUID] = []
    private(set) var sessionRevokes: [UUID] = []
    private(set) var revokeAllCount = 0

    var feed: @Sendable (VisualEvent) -> Void = { _ in }
    let clock = Date(timeIntervalSinceReferenceDate: 820_000_100)

    private func emit(_ event: VisualEvent) { feed(event) }

    private func emit(_ attempt: UUID, _ status: VisualAttemptStatus) {
        emit(.changed(attempt: attempt, status: status, at: clock))
    }

    func status(_ attempt: UUID) -> VisualAttemptStatus? {
        lock.withLock { attempts[attempt]?.status }
    }

    func request(_ pending: VisualPending) {
        lock.withLock { attempts[pending.attempt] = Attempt(pending: pending, status: .awaiting) }
        emit(.requested(pending))
    }

    func change(_ attempt: UUID, _ status: VisualAttemptStatus) {
        lock.withLock { attempts[attempt]?.status = status }
        emit(attempt, status)
    }

    func deliver(_ attempt: UUID, at time: Date, emitting: Bool = true) -> [VisualApprovedStill]? {
        let stills: [VisualApprovedStill]? = lock.withLock {
            guard var state = attempts[attempt], state.status == .approved, !locked else {
                return nil
            }
            state.status = .sending
            attempts[attempt] = state
            return state.stills
        }
        if stills != nil {
            let event = VisualEvent.changed(attempt: attempt, status: .sending, at: time)
            if emitting {
                emit(event)
            } else {
                let feed = feed
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { feed(event) }
            }
        }
        return stills
    }

    @discardableResult
    func settle(_ attempt: UUID, release: VisualRelease, at time: Date) -> VisualAttemptStatus? {
        let (outcome, current): (VisualAttemptStatus?, VisualAttemptStatus?) = lock.withLock {
            guard let known = attempts[attempt]?.status else { return (nil, nil) }
            guard known == .sending else { return (nil, known) }
            let status: VisualAttemptStatus =
                switch release {
                case .whole: .delivered
                case .partial: .interrupted
                case .nothing: .failed
                }
            attempts[attempt]?.status = status
            return (status, status)
        }
        if let outcome { emit(.changed(attempt: attempt, status: outcome, at: time)) }
        return current
    }

    func approve(
        attempt: UUID,
        submission: UUID,
        recipient: VisualRecipient,
        stills: [VisualApprovedStill]
    ) -> VisualApproveOutcome {
        let outcome: VisualApproveOutcome = lock.withLock {
            approved.append((attempt, recipient, stills))
            guard spent.insert(submission).inserted, var state = attempts[attempt], !locked,
                state.status == .awaiting, state.pending.recipient == recipient
            else { return .unavailable }
            state.status = .approved
            state.submission = submission
            state.stills = stills
            attempts[attempt] = state
            return .recorded(fetchUntil: clock.addingTimeInterval(60))
        }
        if case .recorded = outcome { emit(attempt, .approved) }
        return outcome
    }

    @discardableResult
    func decline(attempt: UUID) -> VisualAttemptStatus? {
        let (status, changed): (VisualAttemptStatus?, Bool) = lock.withLock {
            declines.append(attempt)
            guard attempts[attempt]?.status == .awaiting else {
                return (attempts[attempt]?.status, false)
            }
            attempts[attempt]?.status = .declined
            return (.declined, true)
        }
        if changed { emit(attempt, .declined) }
        return status
    }

    func revoke(session: UUID) {
        let ended: [UUID] = lock.withLock {
            sessionRevokes.append(session)
            let live = attempts.filter {
                $0.value.pending.recipient.session == session
                    && [.awaiting, .approved].contains($0.value.status)
            }.map(\.key)
            for id in live { attempts[id]?.status = .revoked }
            return live
        }
        for id in ended { emit(id, .revoked) }
    }

    func revoke(submission: UUID) -> VisualAttemptStatus {
        let (status, attempt): (VisualAttemptStatus, UUID?) = lock.withLock {
            revokes.append(submission)
            spent.insert(submission)
            guard let (id, state) = attempts.first(where: { $0.value.submission == submission })
            else { return (.revoked, nil) }
            guard state.status == .approved else { return (state.status, nil) }
            attempts[id]?.status = .revoked
            return (.revoked, id)
        }
        if let attempt { emit(attempt, .revoked) }
        return status
    }

    func revokeAll() {
        let ended: [UUID] = lock.withLock {
            revokeAllCount += 1
            let live = attempts.filter { [.awaiting, .approved].contains($0.value.status) }.map(
                \.key
            )
            for id in live { attempts[id]?.status = .revoked }
            return live
        }
        for id in ended { emit(id, .revoked) }
    }
}

@MainActor
private final class Previews {
    var results: [Int64: Result<VisualStill, VisualWithheld>] = [:]
    var holding = false
    var held: [CheckedContinuation<Void, Never>] = []
    var calls: [Int64] = []

    func preview(_ frameID: Int64) async -> Result<VisualStill, VisualWithheld> {
        calls.append(frameID)
        if holding { await withCheckedContinuation { held.append($0) } }
        return results[frameID] ?? .failure(.deleted)
    }

    func release() {
        holding = false
        held.forEach { $0.resume() }
        held = []
    }
}

@MainActor
private final class Shown {
    var presented = 0
    var dismissed = 0
}

private let pairingShown = "K7QF-M2PX"

@MainActor
private final class Bench {
    let gate = VisualTestGate()
    let previews = Previews()
    let shown = Shown()
    let base = Date(timeIntervalSinceReferenceDate: 820_000_000)
    let registration = UUID()
    let coordinator: VisualShareCoordinator

    var presented: Int { shown.presented }
    var dismissed: Int { shown.dismissed }

    init() {
        coordinator = VisualShareCoordinator(
            gate: gate,
            preview: { [previews] in await previews.preview($0) },
            present: { [shown] _ in shown.presented += 1 },
            dismiss: { [shown] in shown.dismissed += 1 },
            pairingCode: { _ in pairingShown },
            model: {
                ShareApprovalModel(
                    sink: $0,
                    wait: { _ in try await Task.sleep(for: .seconds(3_600)) }
                )
            }
        )
        let (stream, feed) = AsyncStream.makeStream(of: VisualEvent.self)
        gate.feed = { [deliveries = coordinator.deliveries] in
            deliveries.note($0)
            feed.yield($0)
        }
        coordinator.start(stream)
    }

    var state: ShareApprovalState { coordinator.model.state }

    func still(_ frameID: Int64, seed: UInt8, offset: TimeInterval, display: UInt32 = 7) throws
        -> VisualStill
    {
        let jpeg = try card(seed)
        return VisualStill(
            frameID: frameID,
            capturedAt: base.addingTimeInterval(offset),
            displayID: display,
            appName: "Synthetic",
            image: jpeg,
            mimeType: VisualJPEG.mimeType,
            width: 96,
            height: 64,
            sha256: hex(jpeg)
        )
    }

    func pending(_ stills: [VisualStill], kind: String = VisualClientKind.t3.rawValue)
        -> VisualPending
    {
        let launcher = VisualCodeIdentity(team: "TEAMID1234", identifier: "com.example.client")
        return VisualPending(
            attempt: UUID(),
            code: "K7QF",
            recipient: VisualRecipient(
                client: VisualClient(kind: kind, launcher: launcher),
                registration: registration,
                session: UUID()
            ),
            ask: .instant(base),
            display: nil,
            candidates: stills.map(\.frameID),
            reviewUntil: base.addingTimeInterval(120)
        )
    }

    func offer(_ stills: [VisualStill]) async -> VisualPending {
        for still in stills { previews.results[still.frameID] = .success(still) }
        let pending = pending(stills)
        gate.request(pending)
        await settle()
        return pending
    }

    func button(_ title: String) -> ShareButton? {
        ShareApprovalView(model: coordinator.model).buttons.first { $0.title == title }
    }

    @discardableResult
    func press(_ title: String) async -> Bool {
        guard let button = button(title), button.enabled else { return false }
        button.action()
        await settle()
        return true
    }
}

private func card(_ seed: UInt8) throws -> Data {
    let context = try #require(
        CGContext(
            data: nil,
            width: 96,
            height: 64,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )
    )
    let level = CGFloat(seed) / 255
    context.setFillColor(red: level, green: 1 - level, blue: 0.5, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
    context.setFillColor(red: 1 - level, green: 0.2, blue: level, alpha: 1)
    context.fill(CGRect(x: Int(seed) % 56, y: 12, width: 40, height: 40))
    let image = try #require(context.makeImage())
    let encoded = VisualJPEG.encode(image)
    return try #require(encoded).data
}

private func hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

@MainActor
private func settle() async {
    for _ in 0..<100 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(10))
    for _ in 0..<100 { await Task.yield() }
}

@MainActor
@Suite(.serialized)
struct VisualShareCoordinatorTests {
    @Test(.timeLimit(.minutes(1))) func approvesTheExactPreviewOnceAndReportsTheSend() async throws
    {
        let bench = Bench()
        let still = try bench.still(11, seed: 1, offset: 0)
        let pending = await bench.offer([still])
        guard case .reviewing(let material) = bench.state,
            case .screen(let shown) = material.frames.first
        else { Issue.record("not reviewing: \(bench.state)"); return }
        #expect(shown.jpeg == still.image)
        #expect(material.recipient.code == "K7QF")
        #expect(material.recipient.name == "T3 Code session")
        #expect(material.recipient.launcher == "com.example.client (TEAMID1234)")
        #expect(bench.presented == 1)
        #expect(await bench.press("Approve once"))
        #expect(await bench.press("Approve once") == false)
        #expect(bench.gate.approved.count == 1)
        #expect(bench.gate.approved.first?.recipient == pending.recipient)
        #expect(bench.gate.approved.first?.stills.map(\.sha256) == [hex(still.image)])
        #expect(bench.previews.calls == [11, 11])
        let at = bench.base.addingTimeInterval(30)
        #expect(bench.gate.deliver(pending.attempt, at: at)?.count == 1)
        await settle()
        guard case .approved = bench.state else { Issue.record("\(bench.state)"); return }
        let released = at.addingTimeInterval(0.2)
        bench.gate.settle(pending.attempt, release: .whole, at: released)
        await settle()
        #expect(bench.state == .ended(material, .released(released)))
        #expect(bench.button("Revoke") == nil)
        #expect(bench.gate.deliver(pending.attempt, at: at) == nil)
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func revokeTellsTheTruthAboutARaceWithTheFetch() async throws {
        let early = Bench()
        let first = await early.offer([try early.still(21, seed: 2, offset: 0)])
        await early.press("Approve once")
        await early.press("Revoke")
        guard case .ended(_, .withdrawn) = early.state else {
            Issue.record("\(early.state)"); return
        }
        #expect(early.gate.deliver(first.attempt, at: early.base) == nil)
        early.coordinator.stop()

        let late = Bench()
        let second = await late.offer([try late.still(22, seed: 3, offset: 0)])
        await late.press("Approve once")
        let committed = late.base.addingTimeInterval(40)
        _ = late.gate.deliver(second.attempt, at: committed)
        await settle()
        let pressed = Date()
        late.button("Revoke")?.action()
        #expect(Date().timeIntervalSince(pressed) < 0.2)
        await settle()
        guard case .ended(_, .uncertain(let stopped)) = late.state else {
            Issue.record("\(late.state)"); return
        }
        #expect(stopped == committed)
        #expect(late.gate.status(second.attempt) == .sending)
        late.gate.settle(second.attempt, release: .whole, at: committed.addingTimeInterval(1))
        await settle()
        #expect(late.gate.status(second.attempt) == .delivered)
        late.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func aRequestThatEndsDuringReviewCannotBeApproved() async throws
    {
        for (status, ending) in [
            (VisualAttemptStatus.cancelled, ShareEnding.replaced), (.expired, .expired),
            (.disconnected, .disconnected),
        ] {
            let bench = Bench()
            let pending = await bench.offer([try bench.still(41, seed: 4, offset: 0)])
            bench.gate.change(pending.attempt, status)
            await settle()
            guard case .ended(_, let shown) = bench.state else {
                Issue.record("\(bench.state)"); continue
            }
            #expect(shown == ending)
            #expect(bench.button("Approve once") == nil)
            #expect(bench.gate.approved.isEmpty)
            bench.coordinator.stop()
        }
    }

    @Test(.timeLimit(.minutes(1))) func changedPixelsAreStaleAndNeverApproved() async throws {
        let bench = Bench()
        let pending = await bench.offer([try bench.still(51, seed: 5, offset: 0)])
        bench.previews.results[51] = .success(try bench.still(51, seed: 99, offset: 0))
        await bench.press("Approve once")
        guard case .refused(_, .stale) = bench.state else { Issue.record("\(bench.state)"); return }
        #expect(bench.gate.approved.isEmpty)
        #expect(bench.gate.declines == [pending.attempt])
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func aSetWithAnyWithheldOrSubstitutedFrameLapsesUnseen()
        async throws
    {
        let whole = Bench()
        let shown = try whole.still(61, seed: 6, offset: 0)
        let hidden = try whole.still(62, seed: 7, offset: 2)
        let nearby = try whole.still(63, seed: 8, offset: 4)
        for (withheld, result) in [
            (Int64(62), Result<VisualStill, VisualWithheld>.failure(.hidden)),
            (Int64(63), .success(try whole.still(64, seed: 9, offset: 4))),
        ] {
            let bench = Bench()
            bench.previews.results[61] = .success(shown)
            bench.previews.results[62] = .success(hidden)
            bench.previews.results[63] = .success(nearby)
            bench.previews.results[withheld] = result
            let pending = bench.pending([shown, hidden, nearby])
            bench.gate.request(pending)
            await settle()
            #expect(bench.presented == 0)
            #expect(bench.gate.declines.isEmpty)
            #expect(bench.gate.status(pending.attempt) == .awaiting)
            #expect(bench.gate.approved.isEmpty)
            bench.coordinator.stop()
        }

        _ = await whole.offer([shown, hidden, nearby])
        guard case .reviewing(let material) = whole.state else {
            Issue.record("\(whole.state)"); return
        }
        #expect(material.frames.count == 3)
        whole.coordinator.stop()
        let gone = try whole.still(65, seed: 10, offset: 5)

        let empty = Bench()
        let nothing = empty.pending([gone])
        empty.gate.request(nothing)
        await settle()
        #expect(empty.gate.declines.isEmpty)
        #expect(empty.gate.status(nothing.attempt) == .awaiting)
        #expect(empty.presented == 0)
        #expect(empty.gate.approved.isEmpty)
        empty.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func lockEndsReviewsAndApprovalsAndRefusesNewRequests()
        async throws
    {
        let bench = Bench()
        let still = try bench.still(81, seed: 11, offset: 0)
        let reviewing = await bench.offer([still])
        bench.coordinator.sessionChanged(locked: true)
        await settle()
        #expect(bench.gate.declines.contains(reviewing.attempt))
        #expect(bench.gate.revokeAllCount == 1)
        #expect(bench.dismissed == 1)
        let rendered = bench.previews.calls.count
        let whileLocked = await bench.offer([still])
        #expect(!bench.gate.declines.contains(whileLocked.attempt))
        #expect(bench.presented == 1)
        #expect(bench.previews.calls.count == rendered)
        bench.coordinator.sessionChanged(locked: false)
        let approved = await bench.offer([still])
        #expect(await bench.press("Use this preview"))
        #expect(await bench.press("Approve once"))
        #expect(bench.gate.status(approved.attempt) == .approved)
        bench.coordinator.sessionChanged(locked: true)
        await settle()
        #expect(bench.gate.status(approved.attempt) == .revoked)
        #expect(bench.gate.deliver(approved.attempt, at: bench.base) == nil)
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func lockingWhilePreviewsRenderStopsAndShowsNothing()
        async throws
    {
        let bench = Bench()
        let stills = try (0..<3).map {
            try bench.still(140 + Int64($0), seed: 20 + UInt8($0), offset: Double($0))
        }
        for still in stills { bench.previews.results[still.frameID] = .success(still) }
        bench.previews.holding = true
        bench.gate.request(bench.pending(stills))
        await settle()
        bench.coordinator.sessionChanged(locked: true)
        bench.coordinator.sessionChanged(locked: false)
        bench.previews.release()
        await settle()
        #expect(bench.previews.calls == [140])
        #expect(bench.presented == 0)
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func revokedOrDeclinedDuringReviewClosesTheSheet() async throws {
        for status in [VisualAttemptStatus.revoked, .declined] {
            let bench = Bench()
            let pending = await bench.offer([try bench.still(150, seed: 30, offset: 0)])
            bench.gate.change(pending.attempt, status)
            await settle()
            #expect(bench.state == .cancelled)
            #expect(bench.dismissed == 1)
            #expect(bench.button("Approve once") == nil)
            bench.coordinator.stop()
        }
    }

    @Test func everyRegisteredKindIsNamedExactlyOnTheSheet() throws {
        let bench = Bench()
        let still = try bench.still(171, seed: 43, offset: 0)
        for kind in VisualClientKind.allCases {
            let pending = bench.pending([still], kind: kind.rawValue)
            let named = VisualShareCoordinator.recipient(pending, pairing: pairingShown)
            let recipient = try #require(named)
            #expect(recipient.readableName == "\(kind.displayName) session")
            #expect(recipient.pairing == pairingShown)
            #expect(recipient.isReadable)
            #expect(recipient.readableLauncher == "com.example.client (TEAMID1234)")
        }
        for id in [UUID(), UUID(), UUID()] {
            let code = VisualGate.code(id)
            let pending = VisualPending(
                attempt: id,
                code: code,
                recipient: bench.pending([still]).recipient,
                ask: .instant(bench.base),
                display: nil,
                candidates: [still.frameID],
                reviewUntil: bench.base
            )
            #expect(
                VisualShareCoordinator.recipient(pending, pairing: pairingShown)?.readableCode
                    == code
            )
        }
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func eachReleaseOutcomeShowsOnlyWhatTheEvidenceSupports()
        async throws
    {
        for (outcome, shown) in [
            (VisualRelease.whole, ShareEnding.released(Date.distantPast)),
            (.partial, .uncertain(Date.distantPast)), (.nothing, .unreleased),
        ] {
            let bench = Bench()
            let pending = await bench.offer([try bench.still(180, seed: 44, offset: 0)])
            guard case .reviewing(let material) = bench.state else {
                Issue.record("\(bench.state)"); return
            }
            #expect(await bench.press("Approve once"))
            let committed = bench.base.addingTimeInterval(10)
            _ = bench.gate.deliver(pending.attempt, at: committed)
            await settle()
            guard case .approved = bench.state else { Issue.record("\(bench.state)"); return }
            let released = committed.addingTimeInterval(1)
            bench.gate.settle(pending.attempt, release: outcome, at: released)
            await settle()
            let expected: ShareEnding =
                switch shown {
                case .released: .released(released)
                case .uncertain: .uncertain(released)
                default: shown
                }
            #expect(bench.state == .ended(material, expected))
            let first = bench.gate.status(pending.attempt)
            #expect(bench.gate.settle(pending.attempt, release: .whole, at: released) == first)
            await settle()
            #expect(bench.state == .ended(material, expected))
            bench.coordinator.stop()
        }
    }

    @Test(.timeLimit(.minutes(1))) func withoutAnOutcomeTheSheetStaysApprovedUntilUnconfirmed()
        async throws
    {
        let bench = Bench()
        let pending = await bench.offer([try bench.still(182, seed: 46, offset: 0)])
        guard case .reviewing(let material) = bench.state else {
            Issue.record("\(bench.state)"); return
        }
        #expect(await bench.press("Approve once"))
        _ = bench.gate.deliver(pending.attempt, at: bench.base.addingTimeInterval(13))
        try await Task.sleep(for: .milliseconds(600))
        await settle()
        guard case .approved = bench.state else { Issue.record("\(bench.state)"); return }
        bench.gate.change(pending.attempt, .unconfirmed)
        await settle()
        #expect(bench.state == .ended(material, .uncertain(bench.gate.clock)))
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func aFailureBeforeTheCommitKeptEverything() async throws {
        let bench = Bench()
        let pending = await bench.offer([try bench.still(186, seed: 50, offset: 0)])
        guard case .reviewing(let material) = bench.state else {
            Issue.record("\(bench.state)"); return
        }
        #expect(await bench.press("Approve once"))
        bench.gate.change(pending.attempt, .failed)
        await settle()
        #expect(bench.state == .ended(material, .blocked))
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func aLateOutcomeNeverRelabelsANewerRequest() async throws {
        let bench = Bench()
        let first = await bench.offer([try bench.still(183, seed: 47, offset: 0)])
        #expect(await bench.press("Approve once"))
        _ = bench.gate.deliver(first.attempt, at: bench.base.addingTimeInterval(14))
        await settle()
        let second = await bench.offer([try bench.still(184, seed: 48, offset: 1)])
        guard case .reviewing(let newer) = bench.state else {
            Issue.record("\(bench.state)"); return
        }
        bench.gate.settle(first.attempt, release: .whole, at: bench.base.addingTimeInterval(15))
        try await Task.sleep(for: .milliseconds(500))
        await settle()
        #expect(bench.state == .reviewing(newer))
        #expect(bench.gate.approved.count == 1)
        #expect(bench.gate.status(second.attempt) == .awaiting)
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func aDisconnectBeforeTheCommitStaysNothingShared()
        async throws
    {
        let bench = Bench()
        let pending = await bench.offer([try bench.still(185, seed: 49, offset: 0)])
        guard case .reviewing(let material) = bench.state else {
            Issue.record("\(bench.state)"); return
        }
        #expect(await bench.press("Approve once"))
        bench.gate.change(pending.attempt, .disconnected)
        await settle()
        #expect(bench.state == .ended(material, .disconnected))
        #expect(bench.gate.deliver(pending.attempt, at: bench.base) == nil)
        #expect(
            bench.gate.settle(
                pending.attempt,
                release: .whole,
                at: bench.base.addingTimeInterval(16)
            ) == .disconnected
        )
        await settle()
        #expect(bench.state == .ended(material, .disconnected))
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func theSheetShowsEveryFieldADeliveredStillMayCarry()
        async throws
    {
        let bench = Bench()
        let still = try bench.still(170, seed: 42, offset: 2)
        _ = await bench.offer([still])
        guard case .reviewing(let material) = bench.state,
            case .screen(let shown) = material.frames.first
        else {
            Issue.record("\(bench.state)")
            return
        }
        #expect(material.frames.count == 1)
        #expect(material.displayID == still.displayID)
        #expect(shown.frameID == still.frameID)
        #expect(shown.displayID == still.displayID)
        #expect(shown.capturedAt == still.capturedAt)
        #expect(shown.jpeg == still.image)
        #expect(shown.width == still.width)
        #expect(shown.height == still.height)
        #expect(material.recipient.code == "K7QF")
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func aFrameFromAnotherDisplayLapsesTheWholeRequest()
        async throws
    {
        let bench = Bench()
        let first = try bench.still(160, seed: 40, offset: 0)
        let other = try bench.still(161, seed: 41, offset: 1, display: 9)
        bench.previews.results[160] = .success(first)
        bench.previews.results[161] = .success(other)
        let pending = bench.pending([first, other])
        bench.gate.request(pending)
        await settle()
        #expect(bench.presented == 0)
        #expect(bench.gate.declines.isEmpty)
        #expect(bench.gate.status(pending.attempt) == .awaiting)
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func cancellingNeverLeavesAnApprovalOrAWaitingAgent()
        async throws
    {
        let rendering = Bench()
        let first = await rendering.offer([try rendering.still(101, seed: 13, offset: 0)])
        rendering.previews.holding = true
        await rendering.press("Approve once")
        await rendering.press("Cancel")
        rendering.previews.release()
        await settle()
        #expect(rendering.gate.approved.isEmpty)
        #expect(rendering.gate.revokes.count == 1)
        #expect(rendering.gate.deliver(first.attempt, at: rendering.base) == nil)
        rendering.coordinator.stop()

        let reviewing = Bench()
        let second = await reviewing.offer([try reviewing.still(111, seed: 14, offset: 0)])
        await reviewing.press("Cancel")
        #expect(reviewing.gate.declines == [second.attempt])
        reviewing.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func aNewerRequestNeedsAFreshCheckAndOnlyItIsApproved()
        async throws
    {
        let bench = Bench()
        _ = await bench.offer([try bench.still(121, seed: 15, offset: 0)])
        let stale = bench.button("Approve once")
        let newer = await bench.offer([try bench.still(122, seed: 16, offset: 1)])
        stale?.action()
        await settle()
        #expect(bench.gate.approved.isEmpty)
        #expect(bench.button("Approve once")?.enabled == false)
        #expect(await bench.press("Use this preview"))
        await bench.press("Approve once")
        #expect(bench.gate.approved.map(\.attempt) == [newer.attempt])
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func unnamedClientsLapseUnseenAndStopEndsEverything()
        async throws
    {
        let bench = Bench()
        let still = try bench.still(91, seed: 12, offset: 0)
        bench.previews.results[91] = .success(still)
        let stranger = bench.pending([still], kind: "codex")
        bench.gate.request(stranger)
        await settle()
        #expect(bench.gate.declines.isEmpty)
        #expect(bench.gate.status(stranger.attempt) == .awaiting)
        #expect(bench.presented == 0)
        #expect(bench.previews.calls.isEmpty)
        let pending = await bench.offer([still])
        await bench.press("Approve once")
        bench.coordinator.stop()
        await settle()
        #expect(bench.gate.revokeAllCount >= 1)
        #expect(bench.gate.deliver(pending.attempt, at: bench.base) == nil)
        #expect(bench.dismissed >= 1)
        let presented = bench.presented
        _ = await bench.offer([still])
        #expect(bench.presented == presented)
    }
}
