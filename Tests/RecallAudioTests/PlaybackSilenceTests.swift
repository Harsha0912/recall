import Foundation
import RecallCore
import Testing

@testable import RecallAudio

private let call = ListedApp(processID: 10, bundleID: "com.example.call")
private let callLevel: Float = 0.2
private let piece = AudioChunk.transcriptionSampleRate / 10

private let chrome = PlaybackSilence(
    processID: 30,
    bundleID: "com.google.Chrome",
    name: "Google Chrome",
    situation: "has a window that could not be read",
    fallback: "a Google Chrome window that could not be read"
)

private func helper(on: Bool, watched: Bool = true) -> AudioProcess {
    AudioProcess(
        objectID: 7,
        processID: 31,
        parentProcessID: 30,
        bundleID: "com.google.Chrome.helper",
        isRunningOutput: on,
        watched: watched
    )
}

private func guarded(_ apps: [PlaybackSilence] = [chrome]) -> AudioSilence {
    AudioSilence(bundleIDs: ["com.example.player"], whilePlaying: apps)
}

private func callPieces(in chunks: [AudioChunk]) -> Int {
    chunks.reduce(0) { total, chunk in
        total + chunk.samples.filter { abs($0 - callLevel) < 0.0001 }.count
    } / piece
}

private func louderPieces(in chunks: [AudioChunk]) -> Int {
    chunks.reduce(0) { total, chunk in
        total + chunk.samples.filter { $0 > callLevel + 0.0001 }.count
    } / piece
}

private func startedRig(
    silence: AudioSilence = guarded(),
    watch: FakeOutputWatch? = FakeOutputWatch([helper(on: false)]),
    alsoRunning: [String] = []
) async throws -> SystemAudioRig {
    let rig = try SystemAudioRig(
        silence: silence,
        outputWatch: watch,
        alsoRunning: alsoRunning
    )
    rig.source.setApps([call])
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))
    return rig
}

@Test func aQuietBrowserInDoubtLetsOtherAppsBeRecorded() async throws {
    let rig = try await startedRig()

    rig.source.play([call.processID: callLevel], seconds: 3, from: rig.at(0))
    await rig.survey(at: 3)

    #expect(
        rig.input.statusNote()
            == "Google Chrome has a window that could not be read; "
            + "system audio is silenced while Google Chrome plays"
    )
    let chunks = await rig.finish()
    #expect(callPieces(in: chunks) == 30)
}

@Test func playbackFromABrowserInDoubtDropsAudioFromAQuarterSecondBefore() async throws {
    let watch = FakeOutputWatch([helper(on: false)])
    let rig = try await startedRig(watch: watch)

    rig.source.play([call.processID: callLevel], seconds: 3, from: rig.at(0))
    rig.clock.set(rig.at(3.1))
    watch.set([helper(on: true)])
    rig.source.play([call.processID: callLevel], seconds: 1.9, from: rig.at(3.1))
    await rig.survey(at: 5)

    #expect(rig.input.statusNote()?.hasPrefix("silenced: Google Chrome is playing") == true)
    let chunks = await rig.finish()
    #expect(callPieces(in: chunks) == 28)
}

@Test func audioIsDroppedUntilASurveyHasSeenTheBrowserQuiet() async throws {
    let watch = FakeOutputWatch([helper(on: false)])
    let rig = try await startedRig(silence: AudioSilence(bundleIDs: []), watch: watch)

    rig.source.play([call.processID: callLevel], seconds: 5.5, from: rig.at(0))
    rig.clock.set(rig.at(3))
    watch.set([helper(on: true)])
    rig.clock.set(rig.at(5))
    watch.set([helper(on: false)])
    rig.survey.set(guarded())
    await rig.survey(at: 5.5)

    let chunks = await rig.finish()
    #expect(callPieces(in: chunks) == 27)
}

@Test func aBrowserThatCannotBeMappedSilencesEverythingAsBefore() async throws {
    let rig = try await startedRig(watch: FakeOutputWatch([helper(on: false)], canWatch: false))

    rig.source.play([call.processID: callLevel], seconds: 3, from: rig.at(0))
    await rig.survey(at: 3)

    #expect(rig.input.statusNote() == "silenced: a Google Chrome window that could not be read")
    #expect(rig.source.filters.last == .hearingNothing)
    #expect(await rig.finish().isEmpty)
}

@Test func withNoOutputWatchABrowserInDoubtSilencesEverything() async throws {
    let rig = try await startedRig(watch: nil)

    rig.source.play([call.processID: callLevel], seconds: 3, from: rig.at(0))
    await rig.survey(at: 3)

    #expect(rig.source.filters.last == .hearingNothing)
    #expect(await rig.finish().isEmpty)
}

@Test func aHelperWhoseListenerFailedSilencesEverything() async throws {
    let rig = try await startedRig(watch: FakeOutputWatch([helper(on: false, watched: false)]))

    rig.source.play([call.processID: callLevel], seconds: 3, from: rig.at(0))
    await rig.survey(at: 3)

    #expect(rig.input.statusNote() == "silenced: a Google Chrome window that could not be read")
    #expect(await rig.finish().isEmpty)
}

@Test func aProcessListThatCannotBeReadSilencesEverything() async throws {
    let watch = FakeOutputWatch([helper(on: false)])
    let rig = try await startedRig(watch: watch)

    watch.setReadable(false)
    rig.source.play([call.processID: callLevel], seconds: 3, from: rig.at(0))
    await rig.survey(at: 3)

    #expect(rig.source.filters.last == .hearingNothing)
    #expect(await rig.finish().isEmpty)
}

@Test func playbackTheListenerMissedDropsEverythingHeld() async throws {
    let watch = FakeOutputWatch([helper(on: false)])
    let rig = try await startedRig(watch: watch)

    rig.source.play([call.processID: callLevel], seconds: 3, from: rig.at(0))
    rig.clock.set(rig.at(2))
    watch.set([helper(on: true)], notify: false)
    await rig.survey(at: 3)

    #expect(await rig.finish().isEmpty)
}

@Test func anExcludedAppWithNoWindowSilencesOnlyWhileItPlays() async throws {
    let vault = AudioProcess(objectID: 9, processID: 50, bundleID: "com.example.vault")
    let watch = FakeOutputWatch([vault])
    let rig = try await startedRig(
        silence: AudioSilence(bundleIDs: ["com.example.vault"]),
        watch: watch,
        alsoRunning: ["com.example.vault"]
    )

    rig.source.play([call.processID: callLevel], seconds: 2, from: rig.at(0))
    await rig.survey(at: 2)
    #expect(
        rig.input.statusNote()
            == "com.example.vault is excluded and has no window; "
            + "system audio is silenced while com.example.vault plays"
    )
    rig.source.play([call.processID: callLevel], seconds: 1, from: rig.at(2))
    rig.clock.set(rig.at(3))
    var playing = vault
    playing.isRunningOutput = true
    watch.set([playing])
    rig.source.play([call.processID: callLevel], seconds: 1, from: rig.at(3))
    await rig.survey(at: 4)

    let chunks = await rig.finish()
    #expect(callPieces(in: chunks) == 27)
    #expect(louderPieces(in: chunks) == 0)
}

@Test func theHistoryKeepsAnIntervalWhenItsObjectIsReusedByAnotherProcess() {
    let start = Date(timeIntervalSinceReferenceDate: 1_000)
    var history = OutputHistory(watching: true)
    history.record([helper(on: true)], at: start, heardLive: true)
    let reused = AudioProcess(objectID: 7, processID: 99, bundleID: "com.example.other")
    history.record([reused], at: start.addingTimeInterval(1), heardLive: true)

    #expect(
        history.ranges(for: chrome)
            == [start.addingTimeInterval(-0.25)...Date.distantFuture]
    )
    history.settle(
        surveyStartedAt: start.addingTimeInterval(2),
        finishedAt: start.addingTimeInterval(2.1)
    )
    #expect(
        history.ranges(for: chrome)
            == [start.addingTimeInterval(-0.25)...start.addingTimeInterval(2.1)]
    )
    #expect(!history.isLoud(chrome))
    history.forget(settledBefore: start.addingTimeInterval(3))
    #expect(history.ranges(for: chrome).isEmpty)
}

@Test func aSurveyThatStartedBeforeTheFlagWentOffDoesNotSettleIt() {
    let start = Date(timeIntervalSinceReferenceDate: 1_000)
    var history = OutputHistory(watching: true)
    history.record([helper(on: true)], at: start, heardLive: true)
    history.record([helper(on: false)], at: start.addingTimeInterval(2), heardLive: true)

    history.settle(
        surveyStartedAt: start.addingTimeInterval(1.5),
        finishedAt: start.addingTimeInterval(2.5)
    )

    #expect(history.isLoud(chrome))
}

@Test func aPlaybackSilenceOwnsItsAppItsChildrenAndItsHelperBundles() {
    #expect(chrome.owns(AudioProcess(objectID: 1, processID: 30)))
    #expect(chrome.owns(AudioProcess(objectID: 2, processID: 31, parentProcessID: 30)))
    #expect(
        chrome.owns(AudioProcess(objectID: 3, processID: 32, bundleID: "com.google.chrome.helper"))
    )
    #expect(
        !chrome.owns(AudioProcess(objectID: 4, processID: 33, bundleID: "com.google.chromecast"))
    )
    #expect(!chrome.owns(AudioProcess(objectID: 5, processID: 34, parentProcessID: 1)))
}

@Test func onlyChromiumBrowsersCanBeMapped() {
    #expect(PlaybackMapping.isMappable(browserBundleID: "com.google.Chrome"))
    #expect(PlaybackMapping.isMappable(browserBundleID: "com.brave.Browser"))
    #expect(!PlaybackMapping.isMappable(browserBundleID: "com.apple.Safari"))
    #expect(!PlaybackMapping.isMappable(browserBundleID: "org.mozilla.firefox"))
    #expect(!PlaybackMapping.isMappable(browserBundleID: "com.example.unknown"))
}
