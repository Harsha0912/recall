import CoreGraphics
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallScreen

private struct Shown: WindowAddressSource {
    var frame: CGRect?
    var title: String?
    var shows: BrowserPage
    func address() -> String? { shows.address }
    func page() -> BrowserPage { shows }
}

private let browser = ScreenApp(processID: 12, bundleID: "com.google.Chrome", name: "Google Chrome")
private let pagePlace = CGRect(x: 40, y: 30, width: 800, height: 600)
private let page = ScreenWindow(
    windowID: 1,
    processID: browser.processID,
    title: "Docs",
    frame: pagePlace,
    isOnScreen: true
)
private let pageOnScreen = OnScreenWindow(
    windowID: 1,
    processID: browser.processID,
    title: "Docs",
    frame: pagePlace
)

private func plan(for trial: VisualTrial) -> CaptureFilterPlan {
    let reads = WindowRecords().browserReads(
        windows: [page],
        browserPIDs: [browser.processID],
        inTime: { true },
        candidates: { _ in
            [Shown(frame: pagePlace, title: "Docs - Google Chrome", shows: .unread)]
        }
    )
    return CaptureFilterPlan.make(
        apps: [browser],
        windows: [page],
        exclusions: .defaults,
        ownProcessID: 1,
        browserReads: reads,
        unreadAddress: trial.unreadAddress
    )
}

private func recording(_ trial: VisualTrial) -> RecordingState {
    var state = RecordingState()
    state.visualTrial = trial
    return state
}

@Test func theBrowserSwitchIsOffByDefaultAndMapsToThePolicy() {
    #expect(RecordingState().visualTrial == .off)
    #expect(VisualTrial.off.unreadAddress == .leaveOut)
    #expect(VisualTrial(steadySampling: true).unreadAddress == .leaveOut)
    #expect(VisualTrial(keepUnreadAddressLocally: true).unreadAddress == .keepLocalOnly)
}

@Test func withTheBrowserTrialAnUnreadablePageIsKeptOnlyOnThisMacFromSwitchToStorage()
    async throws
{
    let trial = VisualTrial(keepUnreadAddressLocally: true)
    let planned = plan(for: trial)
    #expect(planned.localOnlyBrowserWindows == [1: "Docs"])
    #expect(planned.exceptedWindowIDs.isEmpty)

    let source = FlowFrameSource(plan: planned, windows: [pageOnScreen])
    let rig = try JoinRig(source: source)
    await rig.recorder.apply(recording(trial))
    try await rig.recorder.start()
    #expect(await source.settings?.trial.unreadAddress == .keepLocalOnly)
    for second in 0..<3 {
        await source.show(x: second * 90, at: Double(second))
    }
    await source.survey(startedAt: 5)
    try await waitUntil { await rig.recorder.frameCounts().kept == 3 }
    #expect(rig.recent.keptCount == 0)
    await rig.recorder.stop()

    let counts = await rig.recorder.frameCounts()
    #expect(counts.droppedForPrivacy == 0)
    #expect(counts.segmentsSaved == 0)
    #expect(counts.localOnlySegmentsSaved == 1)
    #expect(try rig.savedFrames().isEmpty)
    #expect(rig.movies().isEmpty)
    #expect(rig.coverageFiles().count == 2)
    #expect(try rig.localOnlyTimes() == [moment(0), moment(1), moment(2)])
    let local = try rig.reader.localOnlyFrames(from: .distantPast, to: .distantFuture)
    #expect(local.allSatisfy { $0.restriction == .localOnly(.addressUnknown) })
}

@Test func withTheSwitchOffTheSamePageIsPlannedOutAndNothingIsKeptLocally() async throws {
    var planned = plan(for: .off)
    planned.includedProcessIDs.insert(otherWindow.processID)
    #expect(planned.exceptedWindowIDs == [1])
    #expect(planned.localOnlyBrowserWindows.isEmpty)

    let source = FlowFrameSource(plan: planned, windows: [pageOnScreen, otherWindow])
    let rig = try JoinRig(source: source)
    try await rig.recorder.start()
    #expect(await source.settings?.trial.unreadAddress == .leaveOut)
    for second in 0..<3 {
        await source.show(x: second * 90, at: Double(second))
    }
    await source.survey(startedAt: 5)
    try await waitUntil { await rig.recorder.frameCounts().kept == 3 }
    await rig.recorder.stop()

    #expect(await rig.recorder.frameCounts().localOnlySegmentsSaved == 0)
    #expect(try rig.savedFrames().count == 3)
    #expect(rig.coverageFiles().isEmpty)
    #expect(try rig.localOnlyTimes().isEmpty)
}

@Test(arguments: [false, true])
func turningTheBrowserTrialOffDropsLocalOnlyFramesFromAStalePlan(steady: Bool) async throws {
    let trial = VisualTrial(steadySampling: steady, keepUnreadAddressLocally: true)
    let source = FlowFrameSource(plan: plan(for: trial), windows: [pageOnScreen])
    let rig = try JoinRig(source: source)
    await rig.recorder.apply(recording(trial))
    try await rig.recorder.start()
    await source.show(x: 0, at: 0)
    await source.show(x: 90, at: 1)
    await source.survey(startedAt: 2)
    try await waitUntil { await rig.recorder.frameCounts().kept == 2 }

    await rig.recorder.apply(recording(VisualTrial(steadySampling: steady)))
    #expect(await source.startCount == 2)
    #expect(await source.settings?.trial.unreadAddress == .leaveOut)
    await source.show(x: 180, at: 3)
    await source.show(x: 270, at: 4)
    await source.survey(startedAt: 5)
    try await waitUntil { await rig.recorder.frameCounts().seen == 4 }
    #expect(rig.recent.keptCount == 0)
    await rig.recorder.stop()

    let counts = await rig.recorder.frameCounts()
    #expect(counts.kept == 2)
    #expect(counts.droppedForPrivacy == 2)
    #expect(rig.ledger.snapshot.drops[.browserAddressUnavailable] == 2)
    #expect(counts.localOnlySegmentsSaved == 1)
    #expect(try rig.localOnlyTimes() == [moment(0), moment(1)])
    #expect(try rig.savedFrames().isEmpty)
}
