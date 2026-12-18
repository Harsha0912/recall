import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private final class Listing: @unchecked Sendable {
    private let lock = NSLock()
    private var windows: [OnScreenWindow] = []
    private var time = start
    private var reads = 0

    func set(_ windows: [OnScreenWindow]) { lock.withLock { self.windows = windows } }
    func get() -> [OnScreenWindow] {
        lock.withLock {
            reads += 1
            return windows
        }
    }
    var readCount: Int { lock.withLock { reads } }
    func move(to instant: ContinuousClock.Instant) { lock.withLock { time = instant } }
    var now: ContinuousClock.Instant { lock.withLock { time } }
}

private final class Log<Item>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Item] = []

    func add(_ item: Item) { lock.withLock { items.append(item) } }
    var all: [Item] { lock.withLock { items } }
}

private let start = ContinuousClock.now
private let left = CGRect(x: 0, y: 0, width: 1_000, height: 800)
private let right = CGRect(x: 1_000, y: 0, width: 1_000, height: 800)
private let leftPlace = CGRect(x: 100, y: 100, width: 600, height: 500)
private let rightPlace = CGRect(x: 1_100, y: 100, width: 600, height: 500)

private func at(_ seconds: Double) -> ContinuousClock.Instant {
    start + .milliseconds(Int((seconds * 1_000).rounded()))
}

private func shown(_ id: UInt32, _ title: String, pid: Int32 = 12, at frame: CGRect = leftPlace)
    -> OnScreenWindow
{
    OnScreenWindow(windowID: id, processID: pid, title: title, frame: frame)
}

private let docs = shown(200, "Docs")
private let board = shown(201, "Board")
private let boardRight = shown(201, "Board", at: rightPlace)

private func trialPlan() -> CaptureFilterPlan {
    var plan = CaptureFilterPlan(includedProcessIDs: [10, 12], exceptedWindowIDs: [300])
    plan.browserProcessIDs = [12]
    plan.clearedBrowserWindows = [200: "Docs"]
    plan.localOnlyBrowserWindows = [201: "Board"]
    plan.bundleIDs = [10: "com.example.notes", 12: "com.google.Chrome"]
    return plan
}

private func makeGate(_ listing: Listing, plan: CaptureFilterPlan = trialPlan()) -> CaptureGate {
    let gate = CaptureGate(exclusions: .defaults, listWindows: { listing.get() })
    gate.filterApplied(plan, exclusions: .defaults)
    return gate
}

private func drain(_ gate: CaptureGate, _ display: UInt32, _ rect: CGRect) {
    for _ in 0..<CaptureGate.framesInFlight { _ = gate.admission(onDisplay: display, at: rect) }
}

private func visibility(_ admission: CaptureGate.Admission) -> CaptureVisibility? {
    guard case .allowed(let admitted) = admission else { return nil }
    return admitted.visibility
}

private func frame(
    at seconds: Double,
    displayID: UInt32 = 1,
    visibility: CaptureVisibility = .eligible
) throws -> ScreenFrame {
    var frame = ScreenFrame(
        pixelBuffer: try #require(PixelBuffers.make(width: 8, height: 8)),
        capturedAt: Date(timeIntervalSinceReferenceDate: seconds),
        displayID: displayID,
        heldAt: at(seconds)
    )
    frame.visibility = visibility
    return frame
}

private func makeFlow(_ listing: Listing) -> FrameFlow {
    FrameFlow(
        maxFramesPerSecond: 1,
        displays: 1,
        exclusions: .defaults,
        ledger: FrameLedger(now: { listing.now }, write: { _ in }),
        listWindows: { listing.get() },
        now: { listing.now }
    )
}

@Test func aNewFrameIsEligibleUntilSomethingSaysOtherwise() throws {
    #expect(try frame(at: 0).visibility == .eligible)
}

@Test func eachOfTwoDisplaysIsJudgedByTheWindowsOnIt() {
    let listing = Listing()
    let gate = makeGate(listing)
    listing.set([docs, shown(201, "Board", at: rightPlace)])
    drain(gate, 1, left)

    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .eligible)
    #expect(visibility(gate.admission(onDisplay: 2, at: right)) == .localOnly(windowIDs: [201]))

    let spanning = CGRect(x: 700, y: 100, width: 600, height: 500)
    listing.set([docs, shown(201, "Board", at: spanning)])
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [201]))
    #expect(visibility(gate.admission(onDisplay: 2, at: right)) == .localOnly(windowIDs: [201]))
}

@Test func aReadableFrontWindowDoesNotClearALocalOnlyWindowBehindIt() {
    let listing = Listing()
    let gate = makeGate(listing)
    listing.set([docs, shown(201, "Board", at: CGRect(x: 120, y: 120, width: 300, height: 200))])

    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [201]))
}

@Test func aLocalOnlyWindowThatMovesMarksTheFramesStillInFlightOnEveryDisplay() {
    let listing = Listing()
    let gate = makeGate(listing)
    listing.set([docs, board])
    drain(gate, 2, right)
    drain(gate, 1, left)
    #expect(visibility(gate.admission(onDisplay: 2, at: right)) == .eligible)
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [201]))

    listing.set([docs, boardRight])
    for _ in 0..<CaptureGate.framesInFlight {
        #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [201]))
        #expect(visibility(gate.admission(onDisplay: 2, at: right)) == .localOnly(windowIDs: [201]))
    }
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .eligible)
    #expect(visibility(gate.admission(onDisplay: 2, at: right)) == .localOnly(windowIDs: [201]))
}

@Test func aTrialFrameIsDroppedPastTheCarryWhileTheWindowListCannotAccountForIt() {
    let listing = Listing()
    let gate = makeGate(listing)
    listing.set([docs, board])
    _ = gate.admission(onDisplay: 2, at: right)
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [201]))
    listing.set([docs, boardRight])
    for _ in 0...CaptureGate.framesInFlight {
        _ = gate.admission(onDisplay: 1, at: left)
        _ = gate.admission(onDisplay: 2, at: right)
    }
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .eligible)
    #expect(visibility(gate.admission(onDisplay: 2, at: right)) == .localOnly(windowIDs: [201]))

    for partial in [[docs], []] {
        listing.set(partial)
        for _ in 0..<(3 * CaptureGate.framesInFlight) {
            #expect(gate.admission(onDisplay: 1, at: left) == .unjudgedWindow)
            #expect(gate.admission(onDisplay: 2, at: right) == .unjudgedWindow)
            #expect(gate.verdict(onDisplayAt: left) == .unjudgedWindow)
        }
    }

    var caughtUp = trialPlan()
    caughtUp.localOnlyBrowserWindows = [:]
    gate.filterApplied(caughtUp, exclusions: .defaults)
    listing.set([docs])
    for _ in 0..<CaptureGate.framesInFlight {
        #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [201]))
    }
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .eligible)
}

@Test func aWindowListThatCannotAccountForATrialWindowDropsTheFrameAndAsksForASurvey()
    async throws
{
    let listing = Listing()
    let flow = makeFlow(listing)
    await flow.started(plan: trialPlan(), displays: [1])
    listing.set([])

    let first = try frame(at: 0.25)
    #expect(flow.arrived(first, onDisplayAt: left))
    listing.set([docs])
    let second = try frame(at: 0.5)
    #expect(flow.arrived(second, onDisplayAt: left))
    listing.move(to: at(1))
    let result = await flow.surveyed(startedAt: at(1), plan: trialPlan(), displays: [1]) { _ in
        true
    }
    #expect(result.released.isEmpty)
    #expect(flow.ledger.snapshot.drops[.unjudgedWindow] == 2)
}

@Test func aDraggedLocalOnlyWindowMarksDisplaysItNeverListedOn() {
    let listing = Listing()
    let gate = makeGate(listing)
    let elsewhere = CGRect(x: 2_000, y: 0, width: 1_000, height: 800)
    let stranger = shown(202, "Unknown", at: CGRect(x: 2_100, y: 100, width: 300, height: 300))
    listing.set([docs, boardRight])
    drain(gate, 7, elsewhere)
    drain(gate, 1, left)
    listing.set([docs, boardRight, stranger])
    #expect(gate.admission(onDisplay: 7, at: elsewhere) == .unjudgedWindow)
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .eligible)

    let dragged = shown(201, "Board", at: CGRect(x: 1_300, y: 200, width: 600, height: 500))
    listing.set([docs, dragged])
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [201]))
    #expect(visibility(gate.admission(onDisplay: 7, at: elsewhere)) == .localOnly(windowIDs: [201]))
}

@Test func aDisplaysFirstFramesAreLocalOnlyWhileThePlanHasLocalOnlyWindows() {
    let listing = Listing()
    let gate = makeGate(listing)
    listing.set([docs, board])
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [201]))
    for _ in 0..<CaptureGate.framesInFlight {
        #expect(visibility(gate.admission(onDisplay: 2, at: right)) == .localOnly(windowIDs: [201]))
    }
    #expect(visibility(gate.admission(onDisplay: 2, at: right)) == .eligible)

    var plain = trialPlan()
    plain.localOnlyBrowserWindows = [:]
    let later = makeGate(listing, plan: plain)
    listing.set([docs])
    drain(later, 1, left)
    drain(later, 2, right)
    later.filterApplied(trialPlan(), exclusions: .defaults)
    listing.set([docs, board])
    #expect(visibility(later.admission(onDisplay: 2, at: right)) == .localOnly(windowIDs: [201]))
    #expect(visibility(later.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [201]))
}

@Test func aDisplayThatJoinsJustAfterALocalOnlyWindowIsClearedStillMarksIt() {
    let listing = Listing()
    var cleared = trialPlan()
    cleared.localOnlyBrowserWindows = [:]
    cleared.clearedBrowserWindows[201] = "Board"

    let gate = makeGate(listing)
    listing.set([docs, boardRight])
    drain(gate, 1, left)
    gate.filterApplied(cleared, exclusions: .defaults)
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [201]))
    for _ in 0..<CaptureGate.framesInFlight {
        #expect(visibility(gate.admission(onDisplay: 2, at: right)) == .localOnly(windowIDs: [201]))
    }
    #expect(visibility(gate.admission(onDisplay: 2, at: right)) == .eligible)

    let control = makeGate(listing, plan: cleared)
    drain(control, 1, left)
    #expect(visibility(control.admission(onDisplay: 2, at: right)) == .eligible)
}

@Test func aFirstFrameAfterASurveyClearedALocalOnlyWindowIsStillMarked() {
    let listing = Listing()
    var cleared = trialPlan()
    cleared.localOnlyBrowserWindows = [:]
    cleared.clearedBrowserWindows[201] = "Board"
    listing.set([docs, boardRight])

    let gate = makeGate(listing)
    gate.filterApplied(cleared, exclusions: .defaults)
    for _ in 0..<CaptureGate.framesInFlight {
        #expect(visibility(gate.admission(onDisplay: 2, at: right)) == .localOnly(windowIDs: [201]))
    }
    #expect(visibility(gate.admission(onDisplay: 2, at: right)) == .eligible)

    gate.reset()
    gate.filterApplied(cleared, exclusions: .defaults)
    #expect(visibility(gate.admission(onDisplay: 2, at: right)) == .eligible)
}

@Test func aKnownDisplayMarksAWindowASurveyClearedBeforeAnyFrameWasJudgedWithIt() {
    let listing = Listing()
    var plain = trialPlan()
    plain.localOnlyBrowserWindows = [:]
    var cleared = plain
    cleared.clearedBrowserWindows[201] = "Board"

    let gate = makeGate(listing, plan: plain)
    listing.set([docs])
    drain(gate, 1, left)
    drain(gate, 2, right)
    listing.set([docs, board])
    gate.filterApplied(trialPlan(), exclusions: .defaults)
    gate.filterApplied(cleared, exclusions: .defaults)
    #expect(visibility(gate.admission(onDisplay: 2, at: right)) == .localOnly(windowIDs: [201]))
    for _ in 0..<CaptureGate.framesInFlight {
        #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [201]))
    }
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .eligible)

    let control = makeGate(listing, plan: plain)
    listing.set([docs])
    drain(control, 1, left)
    listing.set([docs, board])
    control.filterApplied(cleared, exclusions: .defaults)
    #expect(visibility(control.admission(onDisplay: 1, at: left)) == .eligible)
}

@Test func aDroppedFrameDoesNotUseUpTheMarkAndAQueryNeverDoes() {
    let listing = Listing()
    let gate = makeGate(listing)
    listing.set([board])
    _ = gate.admission(onDisplay: 1, at: left)
    listing.set([docs, boardRight])
    _ = gate.admission(onDisplay: 1, at: left)
    listing.set([boardRight, shown(202, "Unknown")])
    for _ in 0..<10 {
        #expect(gate.admission(onDisplay: 1, at: left) == .unjudgedWindow)
        #expect(gate.verdict(onDisplayAt: left) == .unjudgedWindow)
    }
    listing.set([docs, boardRight])
    for _ in 1..<CaptureGate.framesInFlight {
        #expect(gate.verdict(onDisplayAt: left) == .allowed(FilterInEffect(trialPlan())))
        #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [201]))
    }
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .eligible)
}

@Test func mirroredDisplaysWithTheSameFrameKeepSeparateMarks() {
    let listing = Listing()
    let gate = makeGate(listing)
    listing.set([board])
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [201]))
    #expect(visibility(gate.admission(onDisplay: 3, at: left)) == .localOnly(windowIDs: [201]))

    listing.set([docs, boardRight])
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [201]))
    #expect(visibility(gate.admission(onDisplay: 3, at: left)) == .localOnly(windowIDs: [201]))
}

@Test func aResetForgetsEveryMark() {
    let listing = Listing()
    let gate = makeGate(listing)
    listing.set([board])
    _ = gate.admission(onDisplay: 1, at: left)
    listing.set([docs, boardRight])
    _ = gate.admission(onDisplay: 1, at: left)
    gate.reset()
    var plain = trialPlan()
    plain.localOnlyBrowserWindows = [:]
    gate.filterApplied(plain, exclusions: .defaults)
    listing.set([docs])
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .eligible)
}

@Test func aRenamedLocalOnlyWindowHoldsFramesBackUntilTheNextSurvey() {
    let listing = Listing()
    let gate = makeGate(listing)
    listing.set([shown(201, "Bank - Sign in")])

    #expect(gate.admission(onDisplay: 1, at: left) == .unjudgedWindow)
}

@Test func theLegacyVerdictNeverAllowsALocalOnlyFrame() {
    let listing = Listing()
    let plan = trialPlan()
    let gate = makeGate(listing, plan: plan)

    listing.set([docs, board])
    #expect(gate.verdict(onDisplayAt: left) == .unjudgedWindow)
    #expect(!gate.allowsFrame(onDisplayAt: left))

    listing.set([docs, boardRight])
    #expect(gate.verdict(onDisplayAt: left) == .allowed(FilterInEffect(plan)))

    gate.filterChanging()
    let readsBefore = listing.readCount
    #expect(gate.admission(onDisplay: 1, at: left) == .filterChanging)
    #expect(gate.verdict(onDisplayAt: left) == .filterChanging)
    #expect(listing.readCount == readsBefore)

    let unplanned = CaptureGate(exclusions: .defaults, listWindows: { listing.get() })
    #expect(unplanned.admission(onDisplay: 1, at: left) == .filterChanging)
    #expect(unplanned.verdict(onDisplayAt: left) == .filterChanging)
    #expect(listing.readCount == readsBefore)
}

@Test func theAdmissionListsEveryWindowThatCanShowPixelsWithItsBundle() {
    let listing = Listing()
    let gate = makeGate(listing)
    let notes = shown(400, "Groceries", pid: 10)
    let hidden = shown(300, "Bank")
    let stranger = shown(500, "Other", pid: 77)
    let elsewhere = shown(202, "Docs", at: rightPlace)
    listing.set([docs, hidden, notes, stranger, elsewhere, boardRight])
    drain(gate, 1, left)

    guard case .allowed(let admitted) = gate.admission(onDisplay: 1, at: left) else {
        Issue.record("frame was not admitted")
        return
    }
    #expect(admitted.windows == [docs, notes])
    #expect(admitted.bundleIDs == [10: "com.example.notes", 12: "com.google.Chrome"])
    #expect(admitted.visibility == .eligible)

    var legacy = trialPlan()
    legacy.localOnlyBrowserWindows = [:]
    let legacyGate = makeGate(listing, plan: legacy)
    listing.set([])
    guard case .allowed(let empty) = legacyGate.admission(onDisplay: 1, at: left) else {
        Issue.record("an empty listing was not admitted without the trial")
        return
    }
    #expect(empty.windows.isEmpty)
    #expect(empty.bundleIDs.isEmpty)
    #expect(empty.visibility == .eligible)
    #expect(gate.admission(onDisplay: 1, at: left) == .unjudgedWindow)
}

@Test func admittedFramesKeepTheirVisibilityThroughTheHold() async throws {
    let listing = Listing()
    let flow = makeFlow(listing)
    let plan = trialPlan()
    await flow.started(plan: plan, displays: [1])

    listing.set([docs, board])
    _ = flow.arrived(try frame(at: 0.25), onDisplayAt: left)
    listing.set([docs, boardRight])
    _ = flow.arrived(try frame(at: 0.5), onDisplayAt: left)
    _ = flow.arrived(try frame(at: 0.75, visibility: .localOnly(windowIDs: [9])), onDisplayAt: left)
    listing.move(to: at(1))
    let result = await flow.surveyed(startedAt: at(1), plan: plan, displays: [1]) { _ in true }

    #expect(
        result.released.map(\.visibility) == [
            .localOnly(windowIDs: [201]), .localOnly(windowIDs: [201]),
            .localOnly(windowIDs: [9, 201]),
        ]
    )
}

@Test func aWindowThatLosesItsAddressDropsFramesHeldBeforeTheSurvey() async throws {
    let listing = Listing()
    let flow = makeFlow(listing)
    var before = trialPlan()
    before.localOnlyBrowserWindows = [:]
    var after = before
    after.clearedBrowserWindows = [:]
    after.localOnlyBrowserWindows = [200: "Docs"]
    await flow.started(plan: before, displays: [1])
    listing.set([docs])

    _ = flow.arrived(try frame(at: 0.25), onDisplayAt: left)
    _ = flow.arrived(try frame(at: 0.5), onDisplayAt: left)
    listing.move(to: at(1))
    let applied = Log<UInt32>()
    let result = await flow.surveyed(startedAt: at(1), plan: after, displays: [1]) {
        applied.add($0)
        return true
    }

    #expect(result.released.isEmpty)
    #expect(result.filterChanged)
    #expect(applied.all == [1])
    #expect(visibility(flow.gate.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [200]))

    let control = makeFlow(listing)
    await control.started(plan: before, displays: [1])
    _ = control.arrived(try frame(at: 0.25), onDisplayAt: left)
    let kept = await control.surveyed(startedAt: at(1), plan: before, displays: [1]) { _ in true }
    #expect(kept.released.map(\.visibility) == [.eligible])
}

@Test func aWindowArrivingFromAnotherSpaceIsLocalOnlyBeforeTheStreamShowsIt() async throws {
    let listing = Listing()
    let flow = makeFlow(listing)
    var before = trialPlan()
    before.localOnlyBrowserWindows = [:]
    before.exceptedWindowIDs.insert(201)
    let after = trialPlan()
    await flow.started(plan: before, displays: [1])
    listing.set([docs, board])
    #expect(visibility(flow.gate.admission(onDisplay: 1, at: left)) == .eligible)

    let seen = Log<CaptureGate.Admission>()
    let gate = flow.gate
    let result = await flow.surveyed(startedAt: at(1), plan: after, displays: [1]) { _ in
        seen.add(gate.admission(onDisplay: 1, at: left))
        return true
    }

    #expect(after.streamChange(from: before) == .widens)
    #expect(result.filterChanged)
    #expect(seen.all.map(visibility) == [.localOnly(windowIDs: [201])])
}

private struct TempBundle {
    let url: URL

    init(files: [String]) throws {
        url = FileManager.default.temporaryDirectory
            .appending(path: "recall-propagation-\(UUID().uuidString)")
            .appending(path: "Shell.app")
        let contents = url.appending(path: "Contents")
        for file in files {
            let path = contents.appending(path: file)
            try FileManager.default.createDirectory(
                at: path.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data().write(to: path)
        }
        let plist: [String: Any] = ["CFBundleName": "Shell"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
    }

    func remove() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

private struct Shell: WindowAddressSource {
    var frame: CGRect?
    var title: String?
    func address() -> String? { nil }
}

@Test func aDetectedBrowserDropsHeldFramesAndIsLocalOnlyAfterwards() async throws {
    let bundle = try TempBundle(files: ["MacOS/Shell"])
    defer { bundle.remove() }
    let bundleID = "com.example.shell"
    let plain = BrowserDetection(locate: { _ in bundle.url })
    let configured = BrowserDetection(
        alwaysBrowserBundleIDs: [bundleID],
        locate: { _ in bundle.url }
    )
    let screenWindow = ScreenWindow(windowID: 20, processID: 30, title: "Board", frame: leftPlace)
    let app = { (detection: BrowserDetection) in
        ScreenApp(
            processID: 30,
            bundleID: bundleID,
            name: "Shell",
            kind: detection.kind(processID: 30, bundleID: bundleID)
        )
    }
    let before = CaptureFilterPlan.make(
        apps: [app(plain)],
        windows: [screenWindow],
        exclusions: .defaults,
        ownProcessID: 1,
        titleReads: WindowTitleReads(titles: [20: ["Board - Shell"]]),
        unreadAddress: .keepLocalOnly
    )
    let reads = WindowRecords().browserReads(
        windows: [screenWindow],
        browserPIDs: [30],
        inTime: { true },
        candidates: { _ in [Shell(frame: leftPlace, title: "Board - Shell")] }
    )
    let after = CaptureFilterPlan.make(
        apps: [app(configured)],
        windows: [screenWindow],
        exclusions: .defaults,
        ownProcessID: 1,
        browserReads: reads,
        unreadAddress: .keepLocalOnly
    )
    #expect(app(plain).kind == .other)
    #expect(app(configured).kind == .browser)
    #expect(after.localOnlyBrowserWindows == [20: "Board"])

    let listing = Listing()
    let flow = makeFlow(listing)
    await flow.started(plan: before, displays: [1])
    listing.set([shown(20, "Board", pid: 30)])
    _ = flow.arrived(try frame(at: 0.25), onDisplayAt: left)
    listing.move(to: at(1))
    let result = await flow.surveyed(startedAt: at(1), plan: after, displays: [1]) { _ in true }

    #expect(result.released.isEmpty)
    #expect(visibility(flow.gate.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [20]))
}

private struct FixedFront: FrontWindowCheck {
    var answer: FrontWindowVerdict
    func block(for frame: ScreenFrame) -> FrontWindowBlock? { answer.failSafeBlock }
    func verdict(for frame: ScreenFrame, unreadAddress: UnreadAddressPolicy) -> FrontWindowVerdict {
        answer
    }
}

private struct BlockOnlyFront: FrontWindowCheck {
    func block(for frame: ScreenFrame) -> FrontWindowBlock? { nil }
}

@Test func theCheckedFrameMergesTheGateAndTheFrontWindow() throws {
    let gateLocal = try frame(at: 1, visibility: .localOnly(windowIDs: [201]))
    let plain = try frame(at: 1)
    let eligible = FixedFront(answer: .eligible)
    let frontLocal = FixedFront(answer: .localOnly(windowID: 70, app: "Chrome"))
    let blocked = FrontWindowBlock(reason: .blockedHost("bank.example.com"), app: "Chrome")

    let kept = eligible.checked(gateLocal, unreadAddress: .keepLocalOnly, capturedWhileAway: false)
    #expect(kept.blockedBy == nil)
    #expect(kept.frame.visibility == .localOnly(windowIDs: [201]))

    let front = frontLocal.checked(plain, unreadAddress: .keepLocalOnly, capturedWhileAway: true)
    #expect(front.blockedBy == nil)
    #expect(front.capturedWhileAway)
    #expect(front.frame.visibility == .localOnly(windowIDs: [70]))

    let both = frontLocal.checked(
        gateLocal,
        unreadAddress: .keepLocalOnly,
        capturedWhileAway: false
    )
    #expect(both.frame.visibility == .localOnly(windowIDs: [70, 201]))

    let excluded = FixedFront(answer: .excluded(blocked))
        .checked(gateLocal, unreadAddress: .keepLocalOnly, capturedWhileAway: false)
    #expect(excluded.blockedBy == .blockedHost("bank.example.com"))
    #expect(excluded.blockedApp == "Chrome")

    let legacy = eligible.checked(plain, unreadAddress: .leaveOut, capturedWhileAway: false)
    #expect(legacy.blockedBy == nil)
    #expect(legacy.frame.visibility == .eligible)
}

@Test func everyVerdictRefusesAStampedFrameUnderTheLegacyPolicy() throws {
    let gateLocal = try frame(at: 1, visibility: .localOnly(windowIDs: [201]))
    let refused = FrontWindowVerdict.excluded(FrontWindowBlock.unreadAddress)
    let checks: [any FrontWindowCheck] = [
        BlockOnlyFront(), NoFrontWindowCheck(),
        AccessibilityFrontWindowCheck(exclusions: .defaults),
    ]
    for check in checks {
        #expect(check.verdict(for: gateLocal, unreadAddress: .leaveOut) == refused)
    }
    #expect(BlockOnlyFront().verdict(for: gateLocal, unreadAddress: .keepLocalOnly) == .eligible)
    #expect(
        NoFrontWindowCheck().verdict(for: gateLocal, unreadAddress: .keepLocalOnly) == .eligible
    )
}

@Test func aLegacyCallerRefusesEveryLocalOnlyFrameAsAnUnreadAddress() throws {
    let gateLocal = try frame(at: 1, visibility: .localOnly(windowIDs: [201]))
    let plain = try frame(at: 1)
    let checks: [any FrontWindowCheck] = [
        FixedFront(answer: .eligible),
        FixedFront(answer: .localOnly(windowID: 70, app: "Chrome")),
        BlockOnlyFront(),
        NoFrontWindowCheck(),
    ]
    for check in checks {
        let refused = check.checked(gateLocal, unreadAddress: .leaveOut, capturedWhileAway: false)
        #expect(refused.blockedBy == .browserURLUnavailable)
        #expect(refused.frame.visibility == gateLocal.visibility)
    }
    #expect(
        FixedFront(answer: .localOnly(windowID: 70, app: "Chrome"))
            .checked(plain, unreadAddress: .leaveOut, capturedWhileAway: false).blockedBy
            == .browserURLUnavailable
    )
    #expect(NoFrontWindowCheck().block(for: gateLocal) == FrontWindowBlock.unreadAddress)
    #expect(NoFrontWindowCheck().block(for: plain) == nil)
    #expect(
        AccessibilityFrontWindowCheck(exclusions: .defaults).block(for: gateLocal)
            == FrontWindowBlock.unreadAddress
    )
    #expect(
        BlockOnlyFront().checked(gateLocal, unreadAddress: .keepLocalOnly, capturedWhileAway: false)
            .frame.visibility == .localOnly(windowIDs: [201])
    )
    #expect(
        NoFrontWindowCheck()
            .checked(gateLocal, unreadAddress: .keepLocalOnly, capturedWhileAway: false)
            .blockedBy == nil
    )
}

private func readableBoard() -> CaptureFilterPlan {
    var plan = trialPlan()
    plan.localOnlyBrowserWindows = [:]
    plan.clearedBrowserWindows[201] = "Board"
    plan.exceptedWindowIDs = []
    return plan
}

private func afterAFailedWidening(
    to readable: CaptureFilterPlan,
    from shown: CaptureFilterPlan,
    gate: CaptureGate
) async -> FilterSync {
    var state = FilterSync()
    state.started(on: [1], plan: shown)
    let failed = await state.sync(
        to: readable,
        displays: [1],
        now: at(0),
        gate: gate,
        exclusions: .defaults,
        apply: { _ in false }
    )
    #expect(failed == .failed(retryIn: .milliseconds(500), tightened: false))
    return state
}

@Test func aWindowThatLosesItsAddressAgainAfterAFailedWideningClosesTheGate() async {
    let listing = Listing()
    listing.set([docs, board])
    let shown = trialPlan()
    var lost = trialPlan()
    lost.exceptedWindowIDs = []

    let gate = makeGate(listing, plan: shown)
    var state = await afterAFailedWidening(to: readableBoard(), from: shown, gate: gate)
    drain(gate, 1, left)
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .eligible)
    let waiting = await state.sync(
        to: lost,
        displays: [1],
        now: at(0.1),
        gate: gate,
        exclusions: .defaults,
        apply: { _ in true }
    )
    #expect(waiting == .waiting(tightened: true))
    #expect(gate.admission(onDisplay: 1, at: left) == .filterChanging)
    let applied = await state.sync(
        to: lost,
        displays: [1],
        now: at(1),
        gate: gate,
        exclusions: .defaults,
        apply: { _ in true }
    )
    #expect(applied == .applied(tightened: true))
    #expect(visibility(gate.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [201]))

    let returning = makeGate(listing, plan: shown)
    var back = await afterAFailedWidening(to: readableBoard(), from: shown, gate: returning)
    let recovered = await back.sync(
        to: shown,
        displays: [1],
        now: at(1),
        gate: returning,
        exclusions: .defaults,
        apply: { _ in true }
    )
    #expect(recovered == .applied(tightened: true))
    #expect(visibility(returning.admission(onDisplay: 1, at: left)) == .localOnly(windowIDs: [201]))
}

@Test func theSameFailedWideningWithoutLocalOnlyWindowsKeepsItsOutcomes() async {
    var shown = trialPlan()
    shown.localOnlyBrowserWindows = [:]
    var lost = shown
    lost.exceptedWindowIDs = []

    let gate = makeGate(Listing(), plan: shown)
    var state = await afterAFailedWidening(to: readableBoard(), from: shown, gate: gate)
    let waiting = await state.sync(
        to: lost,
        displays: [1],
        now: at(0.1),
        gate: gate,
        exclusions: .defaults,
        apply: { _ in true }
    )
    #expect(waiting == .waiting(tightened: false))
    let recovered = await state.sync(
        to: shown,
        displays: [1],
        now: at(1),
        gate: gate,
        exclusions: .defaults,
        apply: { _ in true }
    )
    #expect(recovered == .applied(tightened: false))
}
