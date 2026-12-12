import Foundation
import RecallCore
import Testing

@testable import RecallAudio

private let call = ListedApp(processID: 10, bundleID: "com.example.call")
private let player = ListedApp(processID: 20, bundleID: "com.example.player")
private let callLevel: Float = 0.2
private let playerLevel: Float = 0.5
private let laterLevel: Float = 0.3
private let perSecond = AudioChunk.transcriptionSampleRate
private let hour: TimeInterval = 3_600

private let chrome = PlaybackSilence(
    processID: 30,
    bundleID: "com.google.Chrome",
    name: "Google Chrome",
    situation: "has a window that could not be read",
    fallback: "a Google Chrome window that could not be read"
)

private func chromeHelper(on: Bool) -> AudioProcess {
    AudioProcess(
        objectID: 7,
        processID: 31,
        parentProcessID: 30,
        bundleID: "com.google.Chrome.helper",
        isRunningOutput: on
    )
}

private func count(of level: Float, in chunks: [AudioChunk]) -> Int {
    chunks.reduce(0) { total, chunk in
        total + chunk.samples.filter { abs($0 - level) < 0.0001 }.count
    }
}

private func startedRig(
    silence: AudioSilence = AudioSilence(bundleIDs: ["com.example.player"]),
    outputWatch: (any AudioOutputWatch)? = nil
) async throws -> SystemAudioRig {
    let rig = try SystemAudioRig(silence: silence, outputWatch: outputWatch)
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))
    return rig
}

@Test func aWallClockSetBackInsideTheHoldDoesNotStrandAudioHeardBeforeIt() async throws {
    let rig = try await startedRig()

    rig.source.play([call.processID: callLevel], seconds: 2, from: rig.at(0))
    rig.clock.moveWallClock(by: -hour)
    rig.source.play([call.processID: callLevel], seconds: 1, from: rig.at(2))
    await rig.survey(at: 3)
    #expect(rig.input.heldSeconds == 0)

    let chunks = await rig.finish()
    #expect(count(of: callLevel, in: chunks) == 3 * perSecond)
}

@Test func aWallClockSetBackAroundAWindowEventDropsOnlyWhatWasHeardAfterIt() async throws {
    let rig = try await startedRig()

    rig.source.play([call.processID: callLevel], seconds: 1, from: rig.at(0))
    rig.clock.set(rig.at(1))
    rig.clock.moveWallClock(by: -hour)
    rig.windowEvents.fire()
    rig.source.play([call.processID: playerLevel], seconds: 1, from: rig.at(1))
    await rig.survey(at: 2)
    #expect(rig.input.heldSeconds == 0)

    let chunks = await rig.finish()
    #expect(count(of: callLevel, in: chunks) == perSecond)
    #expect(count(of: playerLevel, in: chunks) == 0)
}

@Test func aWallClockSetForwardAfterATighterFilterStillDropsTheSettlingAudio() async throws {
    let rig = try await startedRig()

    rig.source.play([call.processID: callLevel], seconds: 3, from: rig.at(0))
    await rig.survey(at: 3)
    rig.source.setApps([call, player])
    await rig.survey(at: 4)
    #expect(rig.source.filters.last == .leavingOut([player.processID]))

    rig.clock.moveWallClock(by: hour)
    rig.source.push(
        Array(repeating: callLevel + playerLevel, count: perSecond),
        startingAt: rig.at(4)
    )
    rig.source.play([call.processID: laterLevel], seconds: 1, from: rig.at(6))
    await rig.survey(at: 7)

    let chunks = await rig.finish()
    #expect(count(of: callLevel + playerLevel, in: chunks) == 0)
    #expect(count(of: callLevel, in: chunks) == 3 * perSecond)
    #expect(count(of: laterLevel, in: chunks) == perSecond)
}

@Test func aWallClockSetBackAfterATighterFilterDoesNotDropAudioForAnHour() async throws {
    let rig = try await startedRig()

    rig.source.play([call.processID: callLevel], seconds: 3, from: rig.at(0))
    await rig.survey(at: 3)
    rig.source.setApps([call, player])
    await rig.survey(at: 4)

    rig.clock.moveWallClock(by: -hour)
    rig.source.play([call.processID: laterLevel], seconds: 2, from: rig.at(6))
    await rig.survey(at: 8)
    #expect(rig.input.heldSeconds == 0)

    let chunks = await rig.finish()
    #expect(count(of: laterLevel, in: chunks) == 2 * perSecond)
}

@Test func aWallClockSetBackDuringASurveyDoesNotReleaseAudioHeardDuringIt() async throws {
    let rig = try await startedRig()
    let clock = rig.clock
    let source = rig.source

    rig.source.play([call.processID: callLevel], seconds: 3, from: rig.at(0))
    rig.clock.set(rig.at(3))
    rig.survey.onNextAnswer {
        clock.moveWallClock(by: -hour)
        source.play(
            [call.processID: callLevel, player.processID: playerLevel],
            seconds: 1,
            from: clock.wall(at: 3)
        )
        clock.set(clock.wall(at: 4))
    }
    await rig.input.refreshFilter()
    #expect(abs(rig.input.heldSeconds - 1) < 0.01)
    rig.source.setApps([call, player])
    await rig.survey(at: 5)

    let chunks = await rig.finish()
    #expect(count(of: callLevel + playerLevel, in: chunks) == 0)
    #expect(count(of: callLevel, in: chunks) == 3 * perSecond)
}

@Test func aWallClockSetBackWhileAGuardedBrowserPlaysStillDropsWhatItCovered() async throws {
    let watch = FakeOutputWatch([chromeHelper(on: false)])
    let rig = try await startedRig(
        silence: AudioSilence(bundleIDs: [], whilePlaying: [chrome]),
        outputWatch: watch
    )

    rig.source.play([call.processID: callLevel], seconds: 2, from: rig.at(0))
    await rig.survey(at: 2)
    rig.source.play([call.processID: playerLevel], seconds: 0.5, from: rig.at(2))
    rig.clock.set(rig.at(2.5))
    rig.clock.moveWallClock(by: -hour)
    rig.source.play([call.processID: playerLevel], seconds: 0.5, from: rig.at(2.5))
    rig.clock.set(rig.at(3.1))
    watch.set([chromeHelper(on: true)])
    rig.clock.set(rig.at(4))
    watch.set([chromeHelper(on: false)])
    await rig.survey(at: 4.5)
    rig.source.play([call.processID: laterLevel], seconds: 2, from: rig.at(5))
    await rig.survey(at: 7)

    let chunks = await rig.finish()
    #expect(count(of: callLevel, in: chunks) == 2 * perSecond)
    #expect(count(of: playerLevel, in: chunks) == 0)
    #expect(count(of: laterLevel, in: chunks) == 2 * perSecond)
}

private actor HeldSpeechCheck: SpeechCheck {
    private var asked = 0
    private var holding: CheckedContinuation<Void, Never>?
    private var askedWatcher: CheckedContinuation<Void, Never>?

    func verdict(on samples: [Float]) async -> SpeechVerdict {
        asked += 1
        if asked == 1 {
            askedWatcher?.resume()
            askedWatcher = nil
            await withCheckedContinuation { holding = $0 }
        }
        return .speech
    }

    func firstQuestion() async {
        guard asked == 0 else { return }
        await withCheckedContinuation { askedWatcher = $0 }
    }

    func release() {
        holding?.resume()
        holding = nil
    }
}

@Test func releasedAudioStillQueuedWhenADeleteLandsIsNotSaved() async throws {
    let check = HeldSpeechCheck()
    let rig = try SystemAudioRig(keepsSilence: false, speechCheck: check)
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))

    for second in stride(from: 0.0, to: 32, by: 8) {
        rig.source.push(TestAudio.syllables(seconds: 8), startingAt: rig.at(second))
        await rig.survey(at: second + 8)
    }
    await check.firstQuestion()
    rig.source.push(TestAudio.syllables(seconds: 4), startingAt: rig.at(32))
    await rig.survey(at: 36)
    #expect(rig.input.heldSeconds == 0)

    await rig.recorder.discardBuffered()
    rig.source.push(TestAudio.syllables(seconds: 4), startingAt: rig.at(36))
    await rig.survey(at: 40)
    await check.release()

    let chunks = await rig.finish()
    #expect(!chunks.isEmpty)
    #expect(chunks.allSatisfy { $0.startedAt >= rig.at(36) })
}
