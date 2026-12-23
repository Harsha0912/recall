import CoreGraphics
import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallScreen

private let witnessDisplay = CGRect(x: 0, y: 0, width: 640, height: 384)
private let witnessStart = ContinuousClock.now

private func witnessAt(_ seconds: Double) -> ContinuousClock.Instant {
    witnessStart + .milliseconds(Int((seconds * 1_000).rounded()))
}

private final class WitnessClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = witnessStart

    var now: ContinuousClock.Instant { lock.withLock { time } }

    func set(_ seconds: Double) {
        lock.withLock { time = witnessAt(seconds) }
    }
}

private struct App {
    var processID: Int32
    var bundleID: String
    var browser = false
    var windowID: UInt32
    var frame: CGRect
}

private let browserApp = App(
    processID: 42,
    bundleID: "org.example.browser",
    browser: true,
    windowID: 9,
    frame: CGRect(x: 20, y: 20, width: 200, height: 120)
)
private let notesApp = App(
    processID: 50,
    bundleID: "org.example.notes",
    windowID: 11,
    frame: CGRect(x: 300, y: 100, width: 200, height: 150)
)
private let drawApp = App(
    processID: 70,
    bundleID: "org.example.draw",
    windowID: 13,
    frame: CGRect(x: 100, y: 250, width: 120, height: 100)
)
private let mailApp = App(
    processID: 60,
    bundleID: "org.example.mail",
    windowID: 12,
    frame: CGRect(x: 2_000, y: 0, width: 200, height: 150)
)

private func plan(_ apps: [App], naming: Bool = true) -> CaptureFilterPlan {
    var plan = CaptureFilterPlan(
        includedProcessIDs: Set(apps.map(\.processID)),
        exceptedWindowIDs: []
    )
    for app in apps {
        if naming { plan.bundleIDs[app.processID] = app.bundleID }
        if app.browser {
            plan.browserProcessIDs.insert(app.processID)
            plan.clearedBrowserWindows[app.windowID] = "Generated page"
        }
    }
    return plan
}

private func windows(_ apps: [App]) -> [OnScreenWindow] {
    apps.map {
        OnScreenWindow(
            windowID: $0.windowID,
            processID: $0.processID,
            title: $0.browser ? "Generated page" : "",
            frame: $0.frame
        )
    }
}

private func flow(_ apps: [App], clock: WitnessClock) -> FrameFlow {
    let listed = windows(apps)
    return FrameFlow(
        maxFramesPerSecond: 1,
        displays: 1,
        exclusions: .defaults,
        ledger: FrameLedger(),
        listWindows: { listed },
        now: { clock.now }
    )
}

private func arrive(_ flow: FrameFlow, at seconds: Double) {
    var frame = squareFrame(x: Int(seconds) * 40 % 300, at: seconds)
    frame.heldAt = witnessAt(seconds)
    _ = flow.arrived(frame, onDisplayAt: witnessDisplay)
}

private func arriveFill(
    _ flow: FrameFlow,
    requestedAt request: Double,
    at seconds: Double,
    clock: WitnessClock
) {
    clock.set(request)
    let ticket = flow.fillTicket(onDisplay: 1, at: witnessDisplay)
    clock.set(seconds)
    var frame = squareFrame(x: Int(seconds) * 40 % 300, at: request)
    frame.origin = .snapshot
    frame.fillTicket = ticket
    frame.heldAt = witnessAt(seconds)
    _ = flow.arrived(frame, onDisplayAt: witnessDisplay)
}

private func released(
    _ flow: FrameFlow,
    plan target: CaptureFilterPlan,
    surveyAt seconds: Double,
    clock: WitnessClock,
    applying: Bool = true
) async -> [ScreenFrame] {
    clock.set(seconds)
    return await flow.surveyed(startedAt: witnessAt(seconds), plan: target, displays: [1]) { _ in
        applying
    }.released
}

@Test func theWitnessNamesEveryIncludedAppOnTheDisplayOnceABracketExists() async {
    let clock = WitnessClock()
    let apps = [browserApp, notesApp, mailApp]
    let frames = flow(apps, clock: clock)
    await frames.started(plan: plan(apps), displays: [1])
    for second in 0..<3 { arrive(frames, at: Double(second)) }
    let out = await released(frames, plan: plan(apps), surveyAt: 5, clock: clock)

    #expect(out.count == 3)
    #expect(out.first?.apps == nil)
    let named = VisibleApps(
        bundleIDs: ["org.example.browser", "org.example.notes"],
        browserWindows: 1
    )
    #expect(out.dropFirst().allSatisfy { $0.apps == named })
}

@Test func aStaleBracketAnUnnamedAppOrTooManyAppsLeaveNoWitness() async {
    let clock = WitnessClock()
    let named = [browserApp, notesApp]
    let stale = flow(named, clock: clock)
    await stale.started(plan: plan(named), displays: [1])
    arrive(stale, at: 0)
    arrive(stale, at: 3)
    let late = await released(stale, plan: plan(named), surveyAt: 5, clock: clock)
    #expect(late.count == 2)
    #expect(late.allSatisfy { $0.apps == nil })

    let unnamed = flow(named, clock: clock)
    await unnamed.started(plan: plan(named, naming: false), displays: [1])
    for second in 10..<13 { arrive(unnamed, at: Double(second)) }
    let blind = await released(
        unnamed,
        plan: plan(named, naming: false),
        surveyAt: 15,
        clock: clock
    )
    #expect(blind.count == 3)
    #expect(blind.allSatisfy { $0.apps == nil })

    let crowd = (0...CoverageLimits.maxVisibleApps).map {
        App(
            processID: 100 + Int32($0),
            bundleID: "org.example.app\($0)",
            windowID: 200 + UInt32($0),
            frame: CGRect(x: 5 * ($0 % 100), y: 10, width: 100, height: 100)
        )
    }
    let many = flow(crowd, clock: clock)
    await many.started(plan: plan(crowd), displays: [1])
    for second in 20..<23 { arrive(many, at: Double(second)) }
    let full = await released(many, plan: plan(crowd), surveyAt: 25, clock: clock)
    #expect(full.count == 3)
    #expect(full.allSatisfy { $0.apps == nil })
}

@Test func aWidenedFilterNamesTheNewAppAndATightenedOneDropsFramesFromBeforeIt() async {
    let clock = WitnessClock()
    let apps = [browserApp, notesApp]
    let narrow = plan([browserApp])
    let wide = plan(apps)
    var excluding = narrow
    excluding.leftOutProcessIDs = [notesApp.processID]
    let frames = flow(apps, clock: clock)
    await frames.started(plan: narrow, displays: [1])
    for second in 0..<3 { arrive(frames, at: Double(second)) }
    let before = await released(frames, plan: narrow, surveyAt: 3.5, clock: clock)
    #expect(before.count == 3)
    #expect(before.first?.apps == nil)
    #expect(before.dropFirst().allSatisfy { $0.apps?.bundleIDs == ["org.example.browser"] })

    _ = await released(frames, plan: wide, surveyAt: 4, clock: clock)
    for second in 5..<7 { arrive(frames, at: Double(second)) }
    let widened = await released(frames, plan: wide, surveyAt: 8, clock: clock)
    #expect(widened.count == 2)
    #expect(widened.first?.apps == nil)
    #expect(widened.last?.apps?.bundleIDs == ["org.example.browser", "org.example.notes"])

    for second in 9..<11 { arrive(frames, at: Double(second)) }
    let tightened = await released(frames, plan: excluding, surveyAt: 11.5, clock: clock)
    #expect(tightened.isEmpty)
    #expect(frames.ledger.snapshot.drops[.settle] == 2)
    for second in 30..<33 { arrive(frames, at: Double(second)) }
    let after = await released(frames, plan: excluding, surveyAt: 35, clock: clock)
    #expect(after.count == 3)
    #expect(after.first?.apps == nil)
    #expect(after.dropFirst().allSatisfy { $0.apps?.bundleIDs == ["org.example.browser"] })
}

@Test func anAppTheStreamMayStillShowLeavesNoWitnessUntilTheStreamHasDroppedIt() async {
    let clock = WitnessClock()
    let named = ["org.example.browser", "org.example.notes"]
    let frames = flow([browserApp, notesApp, drawApp], clock: clock)
    let shown = plan([browserApp, notesApp])
    await frames.started(plan: shown, displays: [1])
    for second in 0..<3 { arrive(frames, at: Double(second)) }
    let first = await released(frames, plan: shown, surveyAt: 3.5, clock: clock)
    #expect(first.count == 3)
    #expect(first.dropFirst().allSatisfy { $0.apps?.bundleIDs == named })

    let adopted = plan([browserApp])
    _ = await released(frames, plan: adopted, surveyAt: 4, clock: clock)
    for second in 5..<8 { arrive(frames, at: Double(second)) }
    let stale = await released(frames, plan: adopted, surveyAt: 9, clock: clock)
    #expect(stale.count == 3)
    #expect(stale.allSatisfy { $0.apps == nil })

    let swapped = plan([browserApp, drawApp])
    _ = await released(frames, plan: swapped, surveyAt: 10, clock: clock)
    for time in [10.5, 11, 11.5, 12.5, 13] { arrive(frames, at: time) }
    let lagging = await released(frames, plan: swapped, surveyAt: 14, clock: clock)
    #expect(lagging.count == 5)
    #expect(lagging.prefix(3).allSatisfy { $0.apps == nil })
    #expect(
        lagging.dropFirst(3).allSatisfy {
            $0.apps?.bundleIDs == ["org.example.browser", "org.example.draw"]
        }
    )
}

@Test func aRefusedFrameLeavesTheNextFrameWithoutABracket() async {
    let clock = WitnessClock()
    let apps = [browserApp, notesApp]
    let frames = flow(apps, clock: clock)
    await frames.started(plan: plan(apps), displays: [1])
    arrive(frames, at: 0)
    arrive(frames, at: 1)
    frames.gate.filterChanging()
    arrive(frames, at: 1.5)
    frames.gate.filterApplied(plan(apps), exclusions: .defaults)
    arrive(frames, at: 2)
    arrive(frames, at: 2.5)
    let out = await released(frames, plan: plan(apps), surveyAt: 4, clock: clock)
    #expect(out.count == 4)
    #expect(out.map { $0.apps == nil } == [true, false, true, false])
    #expect(frames.ledger.snapshot.drops[.filterChanging] == 1)
}

@Test func aTrialFrameWithAWitnessIsAllowedUntilAWitnessedAppOrHostIsHidden() async throws {
    let apps = [browserApp, notesApp]
    let source = FlowFrameSource(plan: plan(apps), windows: windows(apps))
    let rig = try JoinRig(source: source)
    try showEditorMoment(in: rig.test.context.database)
    var trial = RecordingState()
    trial.visualTrial = VisualTrial(steadySampling: true)
    await rig.recorder.apply(trial)
    try await rig.recorder.start()
    for second in 0..<3 {
        await source.show(x: second * 90, at: Double(second))
    }
    await source.survey(startedAt: 5)
    try await waitUntil { await rig.recorder.frameCounts().kept == 3 }
    await rig.recorder.stop()

    let database = rig.test.context.database
    let files = rig.test.context.mediaFiles
    let frames = try rig.savedFrames()
    #expect(frames.count == 3)
    let open = CoverageReader(database: database, files: files)
    #expect(try open.shareVerdict(for: frames[0]) == .refused(.unattributed))
    for frame in frames.dropFirst() {
        guard case .allowed(let proof) = try open.shareVerdict(for: frame) else {
            Issue.record("frame at \(frame.capturedAt) was not allowed")
            continue
        }
        #expect(
            proof.apps
                == VisibleApps(
                    bundleIDs: ["org.example.browser", "org.example.notes"],
                    browserWindows: 1
                )
        )
    }

    let unrelated = CoverageReader(
        database: database.hiding(ShareFilter(bundleIDs: ["org.example.other"])),
        files: files
    )
    #expect(try unrelated.shareVerdict(for: frames[0]) == .refused(.unattributed))
    for frame in frames.dropFirst() {
        guard case .allowed = try unrelated.shareVerdict(for: frame) else {
            Issue.record("a frame at \(frame.capturedAt) was refused under an unrelated rule")
            continue
        }
    }
    let hiddenApp = CoverageReader(
        database: database.hiding(ShareFilter(bundleIDs: ["org.example.notes"])),
        files: files
    )
    let hiddenHost = CoverageReader(
        database: database.hiding(ShareFilter(hosts: ["example.org"])),
        files: files
    )
    for frame in frames {
        guard case .refused = try hiddenApp.shareVerdict(for: frame) else {
            Issue.record("a frame showing a hidden app was allowed")
            continue
        }
        guard case .refused = try hiddenHost.shareVerdict(for: frame) else {
            Issue.record("a frame showing a browser was allowed under a hidden host")
            continue
        }
    }
}

@Test func aFailedFilterUpdateKeepsTheAppItWouldHaveDroppedInTheStreamSet() async {
    let clock = WitnessClock()
    let frames = flow([browserApp, notesApp, drawApp], clock: clock)
    let shown = plan([browserApp, notesApp])
    let swapped = plan([browserApp, drawApp])
    await frames.started(plan: shown, displays: [1])
    _ = await released(frames, plan: swapped, surveyAt: 1, clock: clock, applying: false)
    for time in [4, 4.5, 5] { arrive(frames, at: time) }
    let failed = await released(frames, plan: swapped, surveyAt: 5.5, clock: clock, applying: false)
    #expect(failed.count == 3)
    #expect(failed.allSatisfy { $0.apps == nil })

    _ = await released(frames, plan: swapped, surveyAt: 20, clock: clock)
    for time in [23, 23.5, 24] { arrive(frames, at: time) }
    let applied = await released(frames, plan: swapped, surveyAt: 25, clock: clock)
    #expect(applied.count == 3)
    #expect(applied.first?.apps == nil)
    #expect(
        applied.dropFirst().allSatisfy {
            $0.apps?.bundleIDs == ["org.example.browser", "org.example.draw"]
        }
    )
}

@Test func aFillIsBracketedFromItsRequestAndMeasuredAtItsArrival() async {
    let clock = WitnessClock()
    let apps = [browserApp, notesApp]
    let frames = flow(apps, clock: clock)
    await frames.started(plan: plan(apps), displays: [1])
    arrive(frames, at: 10)
    arriveFill(frames, requestedAt: 11.95, at: 12.1, clock: clock)
    arrive(frames, at: 12.5)
    arrive(frames, at: 13.05)
    arriveFill(frames, requestedAt: 13, at: 13.1, clock: clock)
    arrive(frames, at: 14)
    arriveFill(frames, requestedAt: 14.5, at: 14.6, clock: clock)
    let out = await released(frames, plan: plan(apps), surveyAt: 15, clock: clock)

    let fills = out.filter { $0.origin == .snapshot }
    #expect(out.count == 7)
    #expect(fills.count == 3)
    #expect(fills.map { $0.apps == nil } == [true, true, false])
    #expect(fills.last?.apps?.bundleIDs == ["org.example.browser", "org.example.notes"])
}

@Test func aFailedUpdateThatWouldAddAnAppKeepsItInTheStreamSetAfterTheGateDropsIt() async {
    let clock = WitnessClock()
    let frames = flow([browserApp, notesApp, drawApp], clock: clock)
    let shown = plan([browserApp, notesApp])
    let wider = plan([browserApp, notesApp, drawApp])
    await frames.started(plan: shown, displays: [1])
    _ = await released(frames, plan: wider, surveyAt: 1, clock: clock, applying: false)
    _ = await released(frames, plan: shown, surveyAt: 2, clock: clock)
    for time in [4, 4.5, 5] { arrive(frames, at: time) }
    let out = await released(frames, plan: shown, surveyAt: 6, clock: clock)
    #expect(out.count == 3)
    #expect(out.allSatisfy { $0.apps == nil })
}
