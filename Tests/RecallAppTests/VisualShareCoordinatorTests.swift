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

    func canReview(_ pending: VisualPending) -> Bool {
        status(pending.attempt) == .awaiting && pending.permission == .review
    }

    func previewUnavailable(_ id: UUID) {
        if status(id) == .awaiting { change(id, .failed) }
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
    var parts: [Int64: Result<VisualStill, VisualWithheld>] = [:]
    var holding = false
    var held: [CheckedContinuation<Void, Never>] = []
    var calls: [Int64] = []
    var regions: [VisualRegion?] = []

    func preview(_ frameID: Int64, _ region: VisualRegion?) async -> Result<
        VisualStill, VisualWithheld
    > {
        calls.append(frameID)
        regions.append(region)
        if holding { await withCheckedContinuation { held.append($0) } }
        return (region == nil ? results[frameID] : parts[frameID]) ?? .failure(.deleted)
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

    init(regionSheet: VisualRegionSheet? = nil) {
        coordinator = VisualShareCoordinator(
            gate: gate,
            preview: { [previews] in await previews.preview($0, $1) },
            present: { [shown] _ in shown.presented += 1 },
            dismiss: { [shown] in shown.dismissed += 1 },
            regionSheet: regionSheet ?? { _, _, _, _, _ in nil },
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
            sha256: hex(jpeg),
            crop: nil
        )
    }

    func part(of whole: VisualStill, _ region: VisualRegion, seed: UInt8) throws -> VisualStill {
        let crop = try #require(VisualCrop(region: region, frameWidth: 1920, frameHeight: 1280))
        let encoded = try encodedCard(seed, width: crop.width, height: crop.height)
        let jpeg = encoded.data
        return VisualStill(
            frameID: whole.frameID,
            capturedAt: whole.capturedAt,
            displayID: whole.displayID,
            appName: "Synthetic",
            image: jpeg,
            mimeType: VisualJPEG.mimeType,
            width: encoded.width,
            height: encoded.height,
            sha256: hex(jpeg),
            crop: crop
        )
    }

    func pending(
        _ stills: [VisualStill],
        kind: String = VisualClientKind.t3.rawValue,
        region: VisualRegion? = nil
    ) -> VisualPending {
        let launcher = VisualCodeIdentity(team: "TEAMID1234", identifier: "com.example.client")
        return VisualPending(
            attempt: UUID(),
            recipient: VisualRecipient(
                client: VisualClient(kind: kind, launcher: launcher),
                registration: registration,
                session: UUID()
            ),
            ask: .instant(base),
            display: region == nil ? nil : stills.first?.displayID,
            candidates: stills.map(\.frameID),
            reviewUntil: base.addingTimeInterval(120),
            region: region
        )
    }

    func offer(region: VisualRegion, whole: VisualStill, part: VisualStill) async
        -> VisualPending
    {
        previews.results[whole.frameID] = .success(whole)
        previews.parts[whole.frameID] = .success(part)
        let pending = pending([whole], region: region)
        gate.request(pending)
        await settle()
        return pending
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

private func card(_ seed: UInt8, width: Int = 96, height: Int = 64) throws -> Data {
    try encodedCard(seed, width: width, height: height).data
}

private func encodedCard(_ seed: UInt8, width: Int, height: Int) throws -> VisualJPEG.Encoded {
    let encoded = VisualJPEG.encode(try cardImage(seed, width: width, height: height))
    return try #require(encoded)
}

private func cardImage(_ seed: UInt8, width: Int, height: Int) throws -> CGImage {
    let context = try #require(
        CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )
    )
    let level = CGFloat(seed) / 255
    context.setFillColor(red: level, green: 1 - level, blue: 0.5, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(red: 1 - level, green: 0.2, blue: level, alpha: 1)
    context.fill(CGRect(x: Int(seed) % 56, y: 12, width: 40, height: 40))
    let image = context.makeImage()
    return try #require(image)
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
    @Test(.timeLimit(.minutes(1)), arguments: VisualClientKind.allCases)
    func approvesTheExactPreviewOnceAndReportsTheSend(_ client: VisualClientKind) async throws {
        let bench = Bench()
        let still = try bench.still(11, seed: 1, offset: 0)
        let pending = bench.pending([still], kind: client.rawValue)
        bench.previews.results[still.frameID] = .success(still)
        bench.gate.request(pending)
        await settle()
        guard case .reviewing(let material) = bench.state,
            case .screen(let shown) = material.frames.first
        else { Issue.record("not reviewing: \(bench.state)"); return }
        #expect(shown.jpeg == still.image)
        #expect(material.recipient.request == pending.attempt)
        #expect(material.recipient.name == "\(client.displayName) session")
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

    @Test(.timeLimit(.minutes(1))) func aRegionFailsPromptlyWhenTheSheetCannotShowItsContext()
        async throws
    {
        let bench = Bench()
        let region = try #require(VisualRegion(left: 350, top: 400, width: 400, height: 300))
        let whole = try bench.still(200, seed: 60, offset: 0)
        let pending = await bench.offer(
            region: region,
            whole: whole,
            part: try bench.part(of: whole, region, seed: 61)
        )
        #expect(bench.presented == 0)
        #expect(bench.gate.declines.isEmpty)
        #expect(bench.gate.status(pending.attempt) == .failed)
        #expect(bench.previews.regions == [region, nil])
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func onlyThePartIsApprovedBoundToItsCropAndBytes()
        async throws
    {
        let bench = Bench(regionSheet: VisualShareCoordinator.part)
        let region = try #require(VisualRegion(left: 350, top: 400, width: 400, height: 300))
        let whole = try bench.still(201, seed: 62, offset: 0)
        let part = try bench.part(of: whole, region, seed: 63)
        let pending = await bench.offer(region: region, whole: whole, part: part)
        guard case .reviewing(let material) = bench.state else {
            Issue.record("\(bench.state)"); return
        }
        #expect(material.outgoing.map(\.jpeg) == [part.image])
        #expect(material.part?.context.jpeg == whole.image)
        #expect(material.part?.region.pixels.width == part.crop?.width)
        #expect(material.summary == "1 part of a screen")
        #expect(await bench.press("Approve once"))
        let approved = try #require(bench.gate.approved.first)
        #expect(approved.attempt == pending.attempt)
        #expect(approved.stills.count == 1)
        #expect(approved.stills.first?.sha256 == hex(part.image))
        #expect(approved.stills.first?.sha256 != hex(whole.image))
        #expect(approved.stills.first?.crop == part.crop)
        #expect(approved.stills.first?.crop?.region == region)
        #expect(bench.previews.regions == [region, nil, region])
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func aMissingOrMismatchedPartOrContextLapsesUnseen()
        async throws
    {
        let maker = Bench()
        let region = try #require(VisualRegion(left: 350, top: 400, width: 400, height: 300))
        let other = try #require(VisualRegion(left: 0, top: 0, width: 400, height: 300))
        let whole = try maker.still(202, seed: 64, offset: 0)
        let part = try maker.part(of: whole, region, seed: 65)
        let elsewhere = try maker.still(202, seed: 64, offset: 0, display: 9)
        let later = try maker.still(202, seed: 64, offset: 1)
        let cases: [(Result<VisualStill, VisualWithheld>, Result<VisualStill, VisualWithheld>)] =
            [
                (.failure(.hidden), .success(whole)),
                (.success(part), .failure(.hidden)),
                (.success(whole), .success(whole)),
                (.success(try maker.part(of: whole, other, seed: 65)), .success(whole)),
                (.success(part), .success(try maker.part(of: whole, region, seed: 66))),
                (.success(try maker.part(of: elsewhere, region, seed: 65)), .success(whole)),
                (.success(part), .success(later)),
            ]
        for (shownPart, context) in cases {
            let bench = Bench(regionSheet: VisualShareCoordinator.part)
            bench.previews.results[202] = context
            bench.previews.parts[202] = shownPart
            let pending = bench.pending([whole], region: region)
            bench.gate.request(pending)
            await settle()
            #expect(bench.presented == 0)
            #expect(bench.gate.declines.isEmpty)
            bench.coordinator.stop()
        }
        let stranger = ShareRecipient(
            name: "T3 Code session",
            registration: UUID(),
            launcher: "com.example.client (TEAMID1234)",
            session: UUID(),
            request: UUID()
        )
        let moved = try #require(VisualCrop(region: other, frameWidth: 1920, frameHeight: 1280))
        let swapped = try #require(
            ShareStill(
                frameID: whole.frameID,
                displayID: whole.displayID,
                capturedAt: whole.capturedAt,
                jpeg: try card(99)
            )
        )
        let substitute = try #require(
            ShareStill(
                frameID: part.frameID,
                displayID: part.displayID,
                capturedAt: part.capturedAt,
                jpeg: try card(99, width: part.width, height: part.height)
            )
        )
        let sheets: [VisualRegionSheet] = [
            { _, crop, context, recipient, time in
                VisualShareCoordinator.part(substitute, crop, context, recipient, time)
            },
            { part, crop, context, recipient, time in
                VisualShareCoordinator.part(
                    part,
                    crop,
                    context,
                    recipient,
                    time.addingTimeInterval(30)
                )
            },
            { _, _, context, recipient, time in
                ShareMaterial(time: time, recipient: recipient, frames: [.screen(context)])
            },
            { part, _, _, recipient, time in
                ShareMaterial(time: time, recipient: recipient, frames: [.screen(part)])
            },
            { part, crop, context, _, time in
                VisualShareCoordinator.part(part, crop, context, stranger, time)
            },
            { part, _, context, recipient, time in
                VisualShareCoordinator.part(part, moved, context, recipient, time)
            },
            { part, crop, _, recipient, time in
                VisualShareCoordinator.part(part, crop, swapped, recipient, time)
            },
        ]
        let shownPart = try #require(
            ShareStill(
                frameID: part.frameID,
                displayID: part.displayID,
                capturedAt: part.capturedAt,
                jpeg: part.image
            )
        )
        let shownWhole = try #require(
            ShareStill(
                frameID: whole.frameID,
                displayID: whole.displayID,
                capturedAt: whole.capturedAt,
                jpeg: whole.image
            )
        )
        let crop = try #require(part.crop)
        for sheet in sheets {
            let made = sheet(shownPart, crop, shownWhole, stranger, whole.capturedAt)
            #expect(made != nil)
            let leaky = Bench(regionSheet: sheet)
            _ = await leaky.offer(region: region, whole: whole, part: part)
            #expect(leaky.presented == 0)
            #expect(leaky.gate.declines.isEmpty)
            leaky.coordinator.stop()
        }

        let wrongFrame = try maker.still(209, seed: 64, offset: 0)
        let elsewhereContext = try maker.still(202, seed: 64, offset: 0, display: 9)
        for (shownPart, context) in [
            (try maker.part(of: wrongFrame, region, seed: 65), whole),
            (part, elsewhereContext),
        ] {
            let bench = Bench(regionSheet: VisualShareCoordinator.part)
            bench.previews.results[202] = .success(context)
            bench.previews.parts[202] = .success(shownPart)
            bench.gate.request(bench.pending([whole], region: region))
            await settle()
            #expect(bench.presented == 0)
            bench.coordinator.stop()
        }

        let cropped = Bench()
        cropped.previews.results[202] = .success(part)
        cropped.gate.request(cropped.pending([whole]))
        await settle()
        #expect(cropped.presented == 0)
        cropped.coordinator.stop()
    }

    @Test func aRegionReachesTheSheetOnlyAsTheExactPixelsOfItsCrop() throws {
        let regions = [
            try #require(VisualRegion(left: 0, top: 0, width: 1_000, height: 500)),
            try #require(VisualRegion(left: 990, top: 990, width: 10, height: 10)),
            try #require(VisualRegion(left: 333, top: 333, width: 333, height: 333)),
            try #require(VisualRegion(left: 350, top: 400, width: 400, height: 300)),
        ]
        let frames = [(1920, 1200), (1366, 768), (2560, 1440), (3024, 1964), (1001, 999)]
        for region in regions {
            for (width, height) in frames {
                let crop = try #require(
                    VisualCrop(region: region, frameWidth: width, frameHeight: height)
                )
                let mapped = try #require(VisualShareCoordinator.region(crop))
                let cut = mapped.pixels
                #expect(cut.left == crop.left && cut.top == crop.top)
                #expect(cut.width == crop.width && cut.height == crop.height)
                #expect(mapped.unit == crop.unit)
            }
        }
        let maker = Bench()
        let region = try #require(VisualRegion(left: 350, top: 400, width: 400, height: 300))
        let whole = try maker.still(206, seed: 75, offset: 0)
        let part = try maker.part(of: whole, region, seed: 76)
        let crop = try #require(part.crop)
        let recipient = ShareRecipient(
            name: "T3 Code session",
            registration: UUID(),
            launcher: "com.example.client (TEAMID1234)",
            session: UUID(),
            request: UUID()
        )
        func shown(_ still: VisualStill) throws -> ShareStill {
            try #require(
                ShareStill(
                    frameID: still.frameID,
                    displayID: still.displayID,
                    capturedAt: still.capturedAt,
                    jpeg: still.image
                )
            )
        }
        let made = VisualShareCoordinator.part(
            try shown(part),
            crop,
            try shown(whole),
            recipient,
            whole.capturedAt
        )
        #expect(made?.part?.outgoing.jpeg == part.image)
        #expect(made?.part?.context.jpeg == whole.image)
        #expect(made?.outgoing.count == 1)
        #expect(made?.part?.isNative == true)
        func sized(_ width: Int, _ height: Int) throws -> ShareStill {
            try #require(
                ShareStill(
                    frameID: part.frameID,
                    displayID: part.displayID,
                    capturedAt: part.capturedAt,
                    jpeg: try card(76, width: width, height: height)
                )
            )
        }
        let native = try cardImage(76, width: crop.width, height: crop.height)
        let encodedFirst = VisualJPEG.encode(native)
        let first = try #require(encodedFirst)
        let encodedFallback = VisualJPEG.encode(native, byteLimit: first.data.count - 1)
        let fallback = try #require(encodedFallback)
        #expect(first.width == crop.width && first.height == crop.height)
        #expect(fallback.width == 512 && fallback.height == 256)
        let reduced = try #require(
            ShareStill(
                frameID: part.frameID,
                displayID: part.displayID,
                capturedAt: part.capturedAt,
                jpeg: fallback.data
            )
        )
        let smaller = VisualShareCoordinator.part(
            reduced,
            crop,
            try shown(whole),
            recipient,
            whole.capturedAt
        )
        #expect(smaller?.part?.outgoing.width == 512)
        #expect(smaller?.part?.isNative == false)
        let misshapen = try shown(maker.still(206, seed: 76, offset: 0))
        let elsewhere = try shown(maker.still(207, seed: 75, offset: 0))
        for (outgoing, context) in [
            (misshapen, try shown(whole)),
            (try sized(64, 32), try shown(whole)),
            (try sized(384, 192), try shown(whole)),
            (try shown(part), elsewhere),
            (try shown(whole), try shown(whole)),
        ] {
            let refused = VisualShareCoordinator.part(
                outgoing,
                crop,
                context,
                recipient,
                whole.capturedAt
            )
            #expect(refused == nil)
        }
    }

    @Test(.timeLimit(.minutes(1))) func cancellingARegionDeclinesItAndApprovesNothing()
        async throws
    {
        let bench = Bench(regionSheet: VisualShareCoordinator.part)
        let region = try #require(VisualRegion(left: 350, top: 400, width: 400, height: 300))
        let whole = try bench.still(208, seed: 77, offset: 0)
        let pending = await bench.offer(
            region: region,
            whole: whole,
            part: try bench.part(of: whole, region, seed: 78)
        )
        #expect(bench.presented == 1)
        #expect(await bench.press("Cancel"))
        #expect(bench.gate.declines == [pending.attempt])
        #expect(bench.gate.approved.isEmpty)
        #expect(bench.previews.regions == [region, nil])
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func aLockDuringTheRegionPreviewsShowsNothing() async throws {
        let bench = Bench(regionSheet: VisualShareCoordinator.part)
        let region = try #require(VisualRegion(left: 350, top: 400, width: 400, height: 300))
        let whole = try bench.still(205, seed: 73, offset: 0)
        bench.previews.results[205] = .success(whole)
        bench.previews.parts[205] = .success(try bench.part(of: whole, region, seed: 74))
        bench.previews.holding = true
        bench.gate.request(bench.pending([whole], region: region))
        await settle()
        bench.coordinator.sessionChanged(locked: true)
        bench.previews.release()
        await settle()
        #expect(bench.presented == 0)
        #expect(bench.gate.approved.isEmpty)
        #expect(bench.previews.regions == [region])
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func aChangedPartOrCropIsStaleAndNeverApproved()
        async throws
    {
        let maker = Bench()
        let region = try #require(VisualRegion(left: 350, top: 400, width: 400, height: 300))
        let other = try #require(VisualRegion(left: 0, top: 0, width: 400, height: 300))
        let whole = try maker.still(203, seed: 67, offset: 0)
        let part = try maker.part(of: whole, region, seed: 68)
        let moved = try maker.part(of: whole, other, seed: 68)
        #expect(moved.image == part.image && moved.crop != part.crop)
        for changed in [try maker.part(of: whole, region, seed: 69), moved, whole] {
            let bench = Bench(regionSheet: VisualShareCoordinator.part)
            let pending = await bench.offer(region: region, whole: whole, part: part)
            bench.previews.parts[203] = .success(changed)
            await bench.press("Approve once")
            guard case .refused(_, .stale) = bench.state else {
                Issue.record("\(bench.state)"); return
            }
            #expect(bench.gate.approved.isEmpty)
            #expect(bench.gate.declines == [pending.attempt])
            bench.coordinator.stop()
        }
    }

    @Test(.timeLimit(.minutes(1))) func aNewerRegionReplacesTheOlderAndOnlyItIsApproved()
        async throws
    {
        let bench = Bench(regionSheet: VisualShareCoordinator.part)
        let first = try #require(VisualRegion(left: 350, top: 400, width: 400, height: 300))
        let second = try #require(VisualRegion(left: 100, top: 100, width: 300, height: 200))
        let whole = try bench.still(204, seed: 70, offset: 0)
        _ = await bench.offer(
            region: first,
            whole: whole,
            part: try bench.part(of: whole, first, seed: 71)
        )
        let stale = bench.button("Approve once")
        let newer = await bench.offer(
            region: second,
            whole: whole,
            part: try bench.part(of: whole, second, seed: 72)
        )
        stale?.action()
        await settle()
        #expect(bench.gate.approved.isEmpty)
        #expect(await bench.press("Use this preview"))
        #expect(await bench.press("Approve once"))
        #expect(bench.gate.approved.map(\.attempt) == [newer.attempt])
        #expect(bench.gate.approved.first?.stills.first?.crop?.region == second)
        bench.coordinator.stop()
    }

    @Test(.timeLimit(.minutes(1))) func aSetWithAnyWithheldOrSubstitutedFrameFailsPromptly()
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
            #expect(bench.gate.status(pending.attempt) == .failed)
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
        #expect(empty.gate.status(nothing.attempt) == .failed)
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

    @Test(.timeLimit(.minutes(1))) func permissionChangeDuringDecodeNeverPresentsAStaleSheet()
        async throws
    {
        for ending in [VisualAttemptStatus.revoked, .disconnected, .cancelled, .expired] {
            let bench = Bench()
            let still = try bench.still(142, seed: 45, offset: 0)
            bench.previews.results[142] = .success(still)
            bench.previews.holding = true
            let pending = bench.pending([still])
            bench.gate.request(pending)
            await settle()
            #expect(bench.previews.calls == [142])
            bench.gate.change(pending.attempt, ending)
            bench.previews.release()
            await settle()
            #expect(bench.presented == 0)
            #expect(bench.gate.status(pending.attempt) == ending)
            bench.coordinator.stop()
        }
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
            let named = VisualShareCoordinator.recipient(pending)
            let recipient = try #require(named)
            #expect(recipient.readableName == "\(kind.displayName) session")
            #expect(recipient.session == pending.recipient.session)
            #expect(recipient.isReadable)
            #expect(recipient.readableLauncher == "com.example.client (TEAMID1234)")
        }
        for id in [UUID(), UUID(), UUID()] {
            let pending = VisualPending(
                attempt: id,
                recipient: bench.pending([still]).recipient,
                ask: .instant(bench.base),
                display: nil,
                candidates: [still.frameID],
                reviewUntil: bench.base,
                region: nil
            )
            #expect(
                VisualShareCoordinator.recipient(pending)?.request == id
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
        let pending = await bench.offer([still])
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
        #expect(material.recipient.request == pending.attempt)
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
        #expect(bench.gate.status(pending.attempt) == .failed)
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

    @Test(.timeLimit(.minutes(1))) func unnamedClientsFailWithoutWaitingAndStopEndsEverything()
        async throws
    {
        let bench = Bench()
        let still = try bench.still(91, seed: 12, offset: 0)
        bench.previews.results[91] = .success(still)
        let stranger = bench.pending([still], kind: "unknown-client")
        bench.gate.request(stranger)
        await settle()
        #expect(bench.gate.declines.isEmpty)
        #expect(bench.gate.status(stranger.attempt) == .failed)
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
