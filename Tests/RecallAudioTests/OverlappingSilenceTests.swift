import Foundation
import RecallCore
import Testing

@testable import RecallAudio

private enum OverlappingHold: CaseIterable, Sendable {
    case briefJointHold
    case repeatedJointHold
    case firstGuardDuringJointHold
    case guardStillVisible
    case permittedAfterFreshMapping
}

@Test(arguments: OverlappingHold.allCases)
private func aJointHoldCannotForgetAnActiveBrowser(path: OverlappingHold) async throws {
    let guardSite = PlaybackSilence(
        processID: 30,
        bundleID: "com.google.Chrome",
        name: "Google Chrome",
        situation: "has a blocked site open",
        fallback: "a blocked site in Google Chrome"
    )
    let normal = AudioSilence(bundleIDs: [])
    let limited = AudioSilence(bundleIDs: [], whilePlaying: [guardSite])
    let joint = AudioSilence(
        bundleIDs: [],
        everything: true,
        reason: "another browser cannot be checked",
        whilePlaying: [guardSite]
    )
    let call = AudioProcess(
        objectID: 8,
        processID: 10,
        bundleID: "com.example.call",
        isRunningOutput: true
    )
    var browser = AudioProcess(objectID: 7, processID: 30, bundleID: guardSite.bundleID)
    let watch = FakeOutputWatch([call, browser])
    let rig = try SystemAudioRig(
        silence: path == .firstGuardDuringJointHold ? normal : limited,
        outputWatch: watch
    )
    rig.source.setApps([
        ListedApp(processID: 10, bundleID: call.bundleID),
        ListedApp(processID: 30, bundleID: browser.bundleID),
    ])
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))

    let rate = AudioChunk.transcriptionSampleRate
    let positive = [Float](repeating: 0.2, count: rate)
    let disputed = [Float](repeating: 0.7, count: rate)
    rig.clock.set(rig.at(1.5))
    rig.source.push(positive, startingAt: rig.at(0.5))
    await rig.survey(at: 2)
    #expect(abs(rig.input.ledger.snapshot.released - 1) < 0.00001)

    rig.clock.set(rig.at(3))
    browser.isRunningOutput = true
    watch.set([call, browser])
    watch.setReadable(false)
    await rig.survey(at: 4)
    watch.setReadable(true)
    rig.survey.set(joint)
    let resume: Double =
        path == .briefJointHold || path == .firstGuardDuringJointHold ? 8 : 22
    for time in stride(from: 6.0, to: resume, by: 2) {
        await rig.survey(at: time)
        #expect(rig.source.filters.last == .hearingNothing)
    }
    rig.clock.set(rig.at(resume - 0.25))
    rig.source.push(disputed, startingAt: rig.at(resume - 1.25))
    #expect(abs(rig.input.ledger.snapshot.released - 1) < 0.00001)

    let browserStopped = path == .permittedAfterFreshMapping
    if browserStopped {
        browser.isRunningOutput = false
        watch.set([call, browser])
    }
    rig.survey.set(path == .guardStillVisible || browserStopped ? limited : normal)
    await rig.survey(at: resume)
    rig.clock.set(rig.at(resume + 1.25))
    rig.source.push(browserStopped ? positive : disputed, startingAt: rig.at(resume + 0.25))
    await rig.survey(at: resume + 2)
    let expectedReleased = browserStopped ? 2.0 : 1.0
    #expect(abs(rig.input.ledger.snapshot.released - expectedReleased) < 0.00001)

    rig.clock.set(rig.at(resume + 3))
    browser.isRunningOutput = false
    watch.set([call, browser])
    await rig.survey(at: resume + 4)
    rig.clock.set(rig.at(resume + 5.25))
    rig.source.push(positive, startingAt: rig.at(resume + 4.25))
    await rig.survey(at: resume + 6)
    let tally = rig.input.ledger.snapshot
    #expect(abs(tally.received - 4) < 0.00001)
    #expect(abs(tally.released - expectedReleased - 1) < 0.00001)
    #expect(abs(tally.dropped - (browserStopped ? 1.0 : 2.0)) < 0.00001)
    let chunks = await rig.finish()
    let samples = chunks.flatMap(\.samples)
    #expect(samples.count == (browserStopped ? 3 : 2) * rate)
    #expect(samples.allSatisfy { abs($0 - 0.2) < 0.0001 })
}
