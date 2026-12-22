import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallScreen

private func recorder(
    _ test: VisualTestFolder,
    source: FakeFrameSource = FakeFrameSource(),
    frontWindow: FakeFrontWindow = FakeFrontWindow(),
    segmentDuration: TimeInterval = 300
) -> FrameRecorder {
    FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: frontWindow,
        segmentDuration: segmentDuration,
        now: { moment(100) }
    )
}

@Test func textOnlyModeNeverStartsTheSource() async throws {
    let test = try VisualTestFolder(visualRecord: VisualRecordSettings(enabled: false))
    let source = FakeFrameSource()
    let frames = recorder(test, source: source)

    try await frames.start()
    #expect(await source.startCount == 0)
    #expect(await frames.statusLine() == "off (text only)")
}

@Test func theSwitchTurnsCaptureOffAndOn() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let frames = recorder(test, source: source)

    await frames.apply(RecordingState(visualRecordEnabled: false))
    try await frames.start()
    #expect(await source.startCount == 0)

    await frames.apply(RecordingState())
    #expect(await source.startCount == 1)
    #expect(await source.settings?.maxFramesPerSecond == 1)
    #expect(name(frames) == "Visual record")

    await frames.stop()
    #expect(await source.stopCount == 1)
}

private func name(_ source: any CaptureSource) -> String { source.name }

@Test func startingNotesSinceWhenPrivateWindowsAreOff() async throws {
    let test = try VisualTestFolder()
    let note = PrivateWindowNote(dataDirectory: test.folder)
    func run(recordingPrivateWindows: Bool, at seconds: TimeInterval) async throws {
        var context = test.context
        context.config.exclusions.recordsPrivateWindows = recordingPrivateWindows
        let frames = FrameRecorder(
            context: context,
            source: FakeFrameSource(),
            frontWindow: FakeFrontWindow(),
            now: { moment(seconds) }
        )
        try await frames.start()
        await frames.stop()
    }

    #expect(note.offSince == nil)
    try await run(recordingPrivateWindows: false, at: 100)
    #expect(note.offSince == moment(100))
    try await run(recordingPrivateWindows: false, at: 200)
    #expect(note.offSince == moment(100))
    try await run(recordingPrivateWindows: true, at: 300)
    #expect(note.offSince == nil)
    try await run(recordingPrivateWindows: false, at: 400)
    #expect(note.offSince == moment(400))
}

@Test func aNoteThatCannotBeClearedKeepsPrivateWindowsUnrecorded() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let note = test.folder.appendingPathComponent(PrivateWindowNote.fileName)
    try Data("damaged".utf8).write(to: note)
    try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: note.path)
    defer {
        try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: note.path)
    }
    var context = test.context
    context.config.exclusions.recordsPrivateWindows = true
    let frames = FrameRecorder(
        context: context,
        source: source,
        frontWindow: FakeFrontWindow(),
        now: { moment(100) }
    )
    try await frames.start()
    #expect(await source.startCount == 0)
    await frames.stop()
}

@Test func framesFromTheSourceAreSavedEncryptedAtStop() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let frames = recorder(test, source: source)
    try await frames.start()

    for step in 0..<3 {
        await source.send(squareFrame(x: step * 100, at: Double(step) * 2))
        try await waitUntil { await frames.frameCounts().seen == step + 1 }
    }
    await frames.stop()

    let counts = await frames.frameCounts()
    #expect(counts.kept == 3)
    #expect(counts.segmentsSaved == 1)
    let segments = try test.context.database.video.segments(from: .distantPast, to: .distantFuture)
    #expect(segments.count == 1)
    #expect(segments.first?.startedAt == moment(0))
    #expect(segments.first?.endedAt == moment(100))
    #expect(segments.first?.width == 320)
    let saved = try test.context.database.video.frames(from: .distantPast, to: .distantFuture)
    #expect(saved.map(\.offsetMilliseconds) == [0, 2_000, 4_000])

    let files = test.allFiles()
    #expect(files.allSatisfy { $0.hasPrefix("recall.db") || $0.hasSuffix(".mp4.enc") })
    let path = try #require(segments.first?.file)
    let raw = try Data(contentsOf: test.folder.appendingPathComponent(path))
    #expect(raw.range(of: Data("ftyp".utf8)) == nil)
    #expect(try test.files().read(path).range(of: Data("ftyp".utf8)) != nil)
}

@Test func pauseThrowsTheOpenSegmentAway() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let frames = recorder(test, source: source)
    try await frames.start()
    await source.send(squareFrame(x: 0, at: 0))
    try await waitUntil { await frames.frameCounts().kept == 1 }

    await frames.apply(RecordingState(paused: true))

    #expect(await source.stopCount == 1)
    #expect(await frames.statusLine() == "paused")
    #expect(try test.context.database.video.frameCount() == 0)
    #expect(test.allFiles().allSatisfy { $0.hasPrefix("recall.db") })
}

@Test func unchangedFramesAndPrivateWindowsAreNotKept() async throws {
    let test = try VisualTestFolder()
    let frontWindow = FakeFrontWindow()
    let frames = recorder(test, frontWindow: frontWindow)

    await frames.handle(squareFrame(x: 0, at: 0))
    await frames.handle(squareFrame(x: 0, at: 1))
    await frames.handle(squareFrame(x: 150, at: 2), blockedBy: .privateWindow)
    await frames.handle(squareFrame(x: 150, at: 3))

    let counts = await frames.frameCounts()
    #expect(counts.seen == 4)
    #expect(counts.kept == 2)
    #expect(counts.droppedForPrivacy == 1)
}

@Test func aLongRecordingRollsOverIntoNewSegments() async throws {
    let test = try VisualTestFolder()
    let frames = recorder(test, segmentDuration: 10)

    for step in 0..<9 {
        await frames.handle(squareFrame(x: (step % 2) * 150, at: Double(step) * 3))
    }
    await frames.saveOpenSegments(endingAt: moment(27))

    let segments = try test.context.database.video.segments(from: .distantPast, to: .distantFuture)
    #expect(segments.map(\.startedAt) == [moment(0), moment(12), moment(24)])
    #expect(segments.map(\.endedAt) == [moment(12), moment(24), moment(27)])
    #expect(try test.context.database.video.frameCount() == 9)
}

@Test func framesLinkToTheTextMomentOnScreen() async throws {
    let test = try VisualTestFolder()
    try test.context.database.moments.insert(
        Moment(
            timestamp: moment(1),
            appName: "Notes",
            bundleID: "com.apple.Notes",
            windowTitle: "Plan",
            text: "plan",
            source: .accessibility
        )
    )
    let frames = recorder(test)
    await frames.handle(squareFrame(x: 0, at: 0))
    await frames.saveOpenSegments(endingAt: moment(5))

    let rowID = try test.context.database.moments.rowID(atOrBefore: moment(1))
    let frame = try test.context.database.video.frame(nearest: moment(0))
    #expect(frame?.momentRowID == rowID)
    #expect(rowID != nil)
}

@Test func discardingDropsTheOpenSegmentAndKeepsRecording() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let frames = recorder(test, source: source)
    try await frames.start()
    await source.send(squareFrame(x: 0, at: 0))
    try await waitUntil { await frames.frameCounts().kept == 1 }

    await frames.discardBuffered()
    await source.send(squareFrame(x: 100, at: 101))
    try await waitUntil { await frames.frameCounts().kept == 2 }
    await frames.stop()

    #expect(await source.stopCount == 1)
    let saved = try test.context.database.video.frames(from: .distantPast, to: .distantFuture)
    #expect(saved.count == 1)
    let segments = try test.context.database.video.segments(from: .distantPast, to: .distantFuture)
    #expect(segments.map(\.startedAt) == [moment(101)])
}

@Test func theHiddenSegmentLengthIsLimited() {
    let key = FrameRecorder.segmentSecondsKey
    #expect(FrameRecorder.segmentDuration(environment: [:]) == 300)
    #expect(FrameRecorder.segmentDuration(environment: [key: "30"]) == 30)
    #expect(FrameRecorder.segmentDuration(environment: [key: "1"]) == 300)
    #expect(FrameRecorder.segmentDuration(environment: [key: "soon"]) == 300)
}

@Test func aNormalPictureRightAfterARequestedOneIsKept() async throws {
    let test = try VisualTestFolder()
    let frames = recorder(test)
    var requested = squareFrame(x: 50, at: 1.5)
    requested.origin = .snapshot

    await frames.handle(squareFrame(x: 0, at: 0))
    await frames.handle(requested)
    await frames.handle(squareFrame(x: 150, at: 2))

    #expect(await frames.frameCounts().kept == 3)
}

@Test func aRequestedPictureNeverReplacesANewerNormalOne() async throws {
    let test = try VisualTestFolder()
    let frames = recorder(test)
    var requested = squareFrame(x: 50, at: 1)
    requested.origin = .snapshot

    await frames.handle(squareFrame(x: 150, at: 1.05))
    await frames.handle(requested)
    #expect(await frames.frameCounts().kept == 1)

    await frames.handle(squareFrame(x: 0, at: 3))
    #expect(await frames.frameCounts().kept == 2)
}

@Test(arguments: [ExclusionReason.frontWindowChanged, .privateWindow, .unidentifiedApp])
func onlyAPictureDroppedForAChangedFrontWindowIsMissed(reason: ExclusionReason) async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let frontWindow = FakeFrontWindow()
    let frames = recorder(test, source: source, frontWindow: frontWindow)
    try await frames.start()
    let missed = try #require(await source.settings?.missed)
    let frame = squareFrame(x: 0, at: 0)
    missed.changed(on: 1, at: frame.heldAt)
    missed.released([frame])
    frontWindow.set(reason)
    await source.send(frame)
    try await waitUntil { await frames.frameCounts().seen == 1 }
    let later = frame.heldAt + .seconds(2)
    #expect(missed.isDue(on: 1, at: later) == (reason == .frontWindowChanged))
    await frames.stop()
}

@Test func steadyRecordingNeverAsksForMissedPictures() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let frames = recorder(test, source: source)
    var state = RecordingState()
    state.visualTrial.steadySampling = true
    await frames.apply(state)
    try await frames.start()
    #expect(await source.settings?.trial.steadySampling == true)
    #expect(await source.settings?.missed == nil)
    await frames.stop()
}
