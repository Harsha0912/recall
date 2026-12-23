import CoreGraphics
import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallScreen

private let pageWindow = OnScreenWindow(
    windowID: 9,
    processID: browserPlace.processID,
    title: browserPlace.title,
    frame: browserPlace.frame
)

private func unreadPlan() -> CaptureFilterPlan {
    var plan = CaptureFilterPlan(includedProcessIDs: [42], exceptedWindowIDs: [300])
    plan.browserProcessIDs = [42]
    plan.localOnlyBrowserWindows[9] = browserPlace.title
    plan.bundleIDs = [42: "org.example.browser"]
    return plan
}

private func readablePlan() -> CaptureFilterPlan {
    var plan = unreadPlan()
    plan.localOnlyBrowserWindows = [:]
    plan.clearedBrowserWindows[9] = browserPlace.title
    plan.exceptedWindowIDs = []
    return plan
}

private func unreadAgainPlan() -> CaptureFilterPlan {
    var plan = unreadPlan()
    plan.exceptedWindowIDs = []
    return plan
}

private struct RelabelRun {
    var counts: FrameCounts
    var received: Int
    var drops: [FrameDrop: Int]
    var saved: [Date]
    var latestPicture: Date?
    var localOnly: [Date]
}

private func relabelAfterAFailedWidening(trial: VisualTrial) async throws -> RelabelRun {
    let clock = JoinClock()
    let source = FlowFrameSource(plan: unreadPlan(), windows: [pageWindow], clock: clock)
    let rig = try JoinRig(source: source)
    var state = RecordingState()
    state.visualTrial = trial
    await rig.recorder.apply(state)
    try await rig.recorder.start()

    await source.survey(startedAt: 0.2, to: readablePlan(), applying: false)
    for step in 0..<7 {
        await source.show(x: step * 40, at: 0.25 + 0.05 * Double(step))
    }
    await source.survey(startedAt: 0.6, to: unreadAgainPlan())
    await source.show(x: 280, at: 0.65)
    await source.survey(startedAt: 1, to: unreadAgainPlan())
    await source.show(x: 0, at: 3.5)
    await source.show(x: 90, at: 4.5)
    await source.survey(startedAt: 5, to: unreadAgainPlan())
    try await waitUntil { await rig.recorder.frameCounts().seen == 2 }

    await source.survey(startedAt: 5.5, to: readablePlan())
    for second in 6...12 {
        await source.show(x: (second % 4) * 70, at: Double(second))
    }
    await source.survey(startedAt: 13, to: readablePlan())
    try await waitUntil {
        let counts = await rig.recorder.frameCounts()
        return counts.seen == 9 && counts.kept + counts.droppedForPrivacy == 9
    }
    let latestPicture = rig.recent.latestPictureTime(for: pictureRequest())
    await rig.recorder.stop()

    return RelabelRun(
        counts: await rig.recorder.frameCounts(),
        received: rig.ledger.snapshot.received,
        drops: rig.ledger.snapshot.drops,
        saved: try rig.savedFrames().map(\.capturedAt),
        latestPicture: latestPicture,
        localOnly: try rig.localOnlyTimes()
    )
}

@Test(arguments: [
    VisualTrial.off,
    VisualTrial(steadySampling: true),
    VisualTrial(keepUnreadAddressLocally: true),
    VisualTrial(steadySampling: true, keepUnreadAddressLocally: true),
])
func framesHeldUnderAClearedVerdictThatGoesStaleNeverReachTheRecorderAsEligible(
    trial: VisualTrial
) async throws {
    let run = try await relabelAfterAFailedWidening(trial: trial)

    #expect(run.received == 17)
    #expect(run.drops[.filterFailed] == 7)
    #expect(run.drops[.filterChanging] == 1)
    #expect(run.counts.seen == 9)
    #expect(run.saved == [moment(11), moment(12)])
    #expect(run.latestPicture == moment(12))
    if trial.keepUnreadAddressLocally {
        #expect(run.drops[.browserAddressUnavailable] == nil)
        #expect(run.counts.droppedForPrivacy == 0)
        #expect(run.counts.kept == 9)
        #expect(run.localOnly == [3.5, 4.5, 6, 7, 8, 9, 10].map(moment))
    } else {
        #expect(run.drops[.browserAddressUnavailable] == 7)
        #expect(run.counts.droppedForPrivacy == 7)
        #expect(run.counts.kept == 2)
        #expect(run.localOnly.isEmpty)
    }
}
