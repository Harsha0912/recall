import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private func recorder(
    _ test: VisualTestFolder,
    source: FakeFrameSource,
    frontWindow: FakeFrontWindow = FakeFrontWindow()
) -> FrameRecorder {
    FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: frontWindow,
        segmentDuration: 300,
        now: { moment(100) }
    )
}

private func steadyState(browserToo: Bool = false) -> RecordingState {
    var state = RecordingState()
    state.visualTrial = VisualTrial(steadySampling: true, keepUnreadAddressLocally: browserToo)
    return state
}

@Test func steadySamplingKeepsEverySecondOfAStillScreen() async throws {
    let test = try VisualTestFolder(visualRecord: VisualRecordSettings(maxFramesPerSecond: 0.5))
    let source = FakeFrameSource()
    let frames = recorder(test, source: source)
    await frames.apply(steadyState(browserToo: true))
    try await frames.start()

    let settings = try #require(await source.settings)
    #expect(settings.trial == VisualTrial(steadySampling: true))
    #expect(settings.maxFramesPerSecond == 1)
    for second in 0..<10 {
        var frame = squareFrame(x: 0, at: Double(second))
        if second.isMultiple(of: 2) { frame.origin = .snapshot }
        await source.send(frame)
        try await waitUntil { await frames.frameCounts().kept == second + 1 }
    }

    let counts = await frames.frameCounts()
    #expect(counts.kept == 10)
    #expect(counts.keptUnchanged == 9)
    #expect(counts.keptFromSnapshots == 5)
    #expect(counts.longestKeptGap == 1)
    #expect(await frames.statusLine().hasPrefix("recording, steady 1/s trial, 10 frames kept"))
    await frames.stop()
}

@Test func withoutTheTrialAStillScreenKeepsOneFrame() async throws {
    let test = try VisualTestFolder(visualRecord: VisualRecordSettings(maxFramesPerSecond: 0.5))
    let source = FakeFrameSource()
    let frames = recorder(test, source: source)
    try await frames.start()

    let settings = try #require(await source.settings)
    #expect(settings.trial == .off)
    #expect(settings.maxFramesPerSecond == 0.5)
    for second in 0..<10 {
        await source.send(squareFrame(x: 0, at: Double(second)))
        try await waitUntil { await frames.frameCounts().seen == second + 1 }
    }
    #expect(!(await frames.statusLine().contains("steady")))
    await frames.stop()

    let counts = await frames.frameCounts()
    #expect(counts.kept == 1)
    #expect(counts.keptUnchanged == 0)
    #expect(counts.longestKeptGap == 0)
}

@Test func onlyTheSteadySwitchRestartsCaptureAndItSavesTheOpenSegment() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let frames = recorder(test, source: source)
    try await frames.start()
    await source.send(squareFrame(x: 0, at: 0))
    try await waitUntil { await frames.frameCounts().kept == 1 }

    var state = RecordingState()
    state.visualTrial.keepUnreadAddressLocally = true
    await frames.apply(state)
    #expect(await source.startCount == 1)
    #expect(await source.settings?.trial == .off)

    state.visualTrial.steadySampling = true
    await frames.apply(state)
    #expect(await source.startCount == 2)
    #expect(await source.stopCount == 1)
    #expect(await source.settings?.trial == VisualTrial(steadySampling: true))
    #expect(await frames.frameCounts().segmentsSaved == 1)

    await frames.apply(state)
    #expect(await source.startCount == 2)

    state.visualTrial.steadySampling = false
    await frames.apply(state)
    #expect(await source.startCount == 3)
    #expect(await source.settings?.trial == .off)
    await frames.stop()
}

@Test func steadySamplingStillDropsFramesFromAPrivateWindow() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let front = FakeFrontWindow()
    let frames = recorder(test, source: source, frontWindow: front)
    await frames.apply(steadyState())
    try await frames.start()

    front.set(.privateWindow)
    for second in 0..<5 {
        var frame = squareFrame(x: 0, at: Double(second))
        frame.origin = .snapshot
        await source.send(frame)
        try await waitUntil { await frames.frameCounts().seen == second + 1 }
    }
    front.set(nil)
    await source.send(squareFrame(x: 0, at: 5))
    try await waitUntil { await frames.frameCounts().kept == 1 }

    let counts = await frames.frameCounts()
    #expect(counts.droppedForPrivacy == 5)
    #expect(counts.kept == 1)
    #expect(counts.keptFromSnapshots == 0)
    await frames.stop()
}
