import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing
import os

@testable import RecallAudio

private actor FakeSpeechCheck: SpeechCheck {
    private let answer: SpeechVerdict
    private let holds: Bool
    private let heldQuestion: Int
    private var waiting: CheckedContinuation<Void, Never>?
    private(set) var asked = 0
    private(set) var answered = 0

    init(_ answer: SpeechVerdict, holds: Bool = false, onQuestion heldQuestion: Int = 1) {
        self.answer = answer
        self.holds = holds
        self.heldQuestion = heldQuestion
    }

    func verdict(on samples: [Float]) async -> SpeechVerdict {
        asked += 1
        if holds, asked == heldQuestion {
            await withCheckedContinuation { waiting = $0 }
        }
        answered += 1
        return answer
    }

    var isWaiting: Bool { waiting != nil }

    func release() {
        waiting?.resume()
        waiting = nil
    }
}

private extension SileroSpeechCheck {
    func checkWhileLoading(_ gate: FakeSpeechCheck) async -> SpeechOutcome {
        Task { await gate.release() }
        return await outcome(on: [0])
    }
}

@Test(.timeLimit(.minutes(20)), arguments: [false, true])
func overlappingSpeechChecksShareTheFirstLoad(fails: Bool) async throws {
    let gate = FakeSpeechCheck(.speech, holds: true)
    let check = SileroSpeechCheck(patience: .seconds(600)) {
        _ = await gate.verdict(on: [])
        if fails { throw CocoaError(.fileReadUnknown) }
        return { samples in samples.first == 1 }
    }
    #expect(await gate.asked == 0)
    let first = Task { await check.outcome(on: [1]) }
    try await waitUntil("the gate to be reached") { await gate.isWaiting }
    let second = await check.checkWhileLoading(gate)
    #expect(await first.value == (fails ? .unavailable : .speech))
    #expect(second == (fails ? .unavailable : .noSpeech))
    #expect(await check.outcome(on: [1]) == (fails ? .unavailable : .speech))
    #expect(await gate.asked == 1)
}

private actor LoadScript {
    private var held: CheckedContinuation<Void, Never>?
    private var open = false
    private(set) var loads = 0

    func load(failing: Int) async throws {
        loads += 1
        let mine = loads
        if !open { await withCheckedContinuation { held = $0 } }
        if mine <= failing { throw CocoaError(.fileReadUnknown) }
    }

    func finish() {
        open = true
        held?.resume()
        held = nil
    }
}

@Test(.timeLimit(.minutes(20)))
func aSlowSpeechCheckModelIsWaitedForOnceAndUsedWhenItLoads() async throws {
    let script = LoadScript()
    let check = SileroSpeechCheck(patience: .seconds(1)) {
        try await script.load(failing: 0)
        return { samples in samples.first == 1 }
    }

    #expect(await check.outcome(on: [1]) == .unavailable)
    let clock = ContinuousClock()
    let later = await clock.measure {
        for _ in 0..<60 { #expect(await check.outcome(on: [0]) == .unavailable) }
    }
    #expect(later < .seconds(55))
    try await waitUntil("the speech check to load once") { await script.loads == 1 }

    await script.finish()
    try await waitUntil("the speech check to hear speech") {
        await check.outcome(on: [1]) == .speech
    }
    #expect(await check.outcome(on: [0]) == .noSpeech)
    #expect(await script.loads == 1)
}

@Test(.timeLimit(.minutes(20)))
func aSpeechCheckModelThatIsSlowAndThenFailsIsTriedAgain() async throws {
    let script = LoadScript()
    let check = SileroSpeechCheck(patience: .milliseconds(50), retryDelay: 0) {
        try await script.load(failing: 1)
        return { samples in samples.first == 1 }
    }
    #expect(await check.outcome(on: [1]) == .unavailable)
    try await waitUntil("the speech check to load once") { await script.loads == 1 }

    await script.finish()

    try await waitUntil("the speech check to hear speech") {
        await check.outcome(on: [1]) == .speech
    }
    #expect(await script.loads == 2)
}

private actor SlowLine {
    private let parts: Int
    private let ignoresCancel: Bool
    private var fetched = 0
    private var active = 0
    private(set) var mostActive = 0
    private(set) var startedAt: [Int] = []

    init(parts: Int, ignoresCancel: Bool = false) {
        self.parts = parts
        self.ignoresCancel = ignoresCancel
    }

    func load() async throws {
        active += 1
        mostActive = max(mostActive, active)
        startedAt.append(fetched)
        defer { active -= 1 }
        while fetched < parts {
            if ignoresCancel {
                await Task.detached { try? await Task.sleep(for: .milliseconds(50)) }.value
            } else {
                try await Task.sleep(for: .milliseconds(50))
            }
            fetched += 1
        }
    }
}

@Test(.timeLimit(.minutes(20)))
func aLineTooSlowForOneTryCarriesOnUntilTheSpeechCheckModelIsThere() async throws {
    let line = SlowLine(parts: 40)
    let check = SileroSpeechCheck(
        patience: .milliseconds(5),
        loadLimit: .milliseconds(600),
        retryDelay: 0
    ) {
        try await line.load()
        return { samples in samples.first == 1 }
    }
    try await waitUntil("the speech check to hear speech") {
        await check.outcome(on: [1]) == .speech
    }
    let starts = await line.startedAt
    #expect(starts.count >= 2)
    #expect(starts == starts.sorted())
    #expect(try #require(starts.last) > 0)
    #expect(await line.mostActive == 1)
}

@Test(.timeLimit(.minutes(20)))
func aLoadThatGoesOnAfterItsLimitIsNeverDoubled() async throws {
    let line = SlowLine(parts: 20, ignoresCancel: true)
    let check = SileroSpeechCheck(
        patience: .milliseconds(5),
        loadLimit: .milliseconds(20),
        retryDelay: 0
    ) {
        try await line.load()
        return { samples in samples.first == 1 }
    }
    try await waitUntil("the speech check to hear speech") {
        await check.outcome(on: [1]) == .speech
    }
    #expect(await line.startedAt == [0])
}

@Test(.timeLimit(.minutes(20)))
func aSpeechCheckModelThatHangsIsGivenUpAndTriedAgain() async throws {
    let line = SlowLine(parts: 1)
    let tries = OSAllocatedUnfairLock(initialState: 0)
    let check = SileroSpeechCheck(
        patience: .milliseconds(5),
        loadLimit: .milliseconds(100),
        retryDelay: 0
    ) {
        let mine = tries.withLock {
            $0 += 1
            return $0
        }
        if mine == 1 { try await Task.sleep(for: .seconds(3_600)) }
        try await line.load()
        return { samples in samples.first == 1 }
    }
    try await waitUntil("the speech check to hear speech") {
        await check.outcome(on: [1]) == .speech
    }
    #expect(tries.withLock { $0 } >= 2)
    #expect(await line.mostActive == 1)
}

@Test(.timeLimit(.minutes(20)), arguments: [false, true])
func soundIsSavedWhileTheSpeechCheckModelIsStillLoading(quits: Bool) async throws {
    let script = LoadScript()
    let check = SileroSpeechCheck(patience: .milliseconds(50)) {
        try await script.load(failing: 0)
        return { _ in true }
    }
    let rig = try SpeechRig(check: check)
    try await rig.recorder.start()

    rig.mic.push(TestAudio.syllables(seconds: quits ? 5 : 31), startingAt: Date())
    if quits {
        try await waitUntil("the recorder to hold sound") { await rig.recorder.isHoldingAudio() }
        await rig.recorder.stop()
    }

    try await waitUntil("one saved clip") { rig.segments.count == 1 }
    await script.finish()
    await rig.recorder.stop()
}

private struct SpeechRig {
    let context: CaptureContext
    let mic = FakeAudioInput()
    let handler = CollectingHandler()
    let recorder: AudioRecorder

    init(check: any SpeechCheck, reportsStreamCounts: Bool = false) throws {
        context = try makeTestContext()
        recorder = AudioRecorder(
            context: context,
            chunkHandler: handler,
            inputs: [.mic: mic, .system: FakeAudioInput()],
            options: AudioRecorderOptions(),
            timing: .fast,
            workFolder: context.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            speechCheck: check,
            reportsStreamCounts: reportsStreamCounts
        )
    }

    var segments: [AudioSegment] {
        (try? context.database.audioSegments.segments(from: .distantPast, to: .distantFuture))
            ?? []
    }

    var mediaFiles: [String] {
        let root = MediaFolder(dataDirectory: context.dataDirectory).root
        return FileManager.default.enumerator(atPath: root.path)?
            .compactMap { $0 as? String }
            .filter { $0.hasSuffix(".enc") } ?? []
    }
}

@Test func soundWithoutSpeechIsNeitherSavedNorTranscribed() async throws {
    let check = FakeSpeechCheck(.noSpeech)
    let rig = try SpeechRig(check: check)
    try await rig.recorder.start()

    rig.mic.push(TestAudio.syllables(seconds: 31), startingAt: Date())

    try await waitUntil("one speech check answer") { await check.answered == 1 }
    await rig.recorder.stop()
    #expect(rig.segments.isEmpty)
    #expect(rig.handler.chunks.isEmpty)
    #expect(rig.mediaFiles.isEmpty)
    #expect(await rig.recorder.statusLine().contains("without speech not saved"))
}

@Test func anUnsureSpeechCheckKeepsTheAudio() async throws {
    let check = FakeSpeechCheck(.unknown)
    let rig = try SpeechRig(check: check)
    try await rig.recorder.start()

    rig.mic.push(TestAudio.syllables(seconds: 31), startingAt: Date())

    try await waitUntil("one clip in the handler") { rig.handler.chunks.count == 1 }
    #expect(rig.segments.count == 1)
    await rig.recorder.stop()
}

@Test func audioDiscardedWhileTheSpeechCheckRunsIsNotSaved() async throws {
    let check = FakeSpeechCheck(.speech, holds: true)
    let rig = try SpeechRig(check: check, reportsStreamCounts: true)
    try await rig.recorder.start()
    rig.mic.push(TestAudio.syllables(seconds: 31), startingAt: Date().addingTimeInterval(-32))
    try await waitUntil("the speech check to begin") { await check.isWaiting }

    #expect(await rig.recorder.statusDetails().contains { $0.contains("checks 1, pending 1") })
    await rig.recorder.discardBuffered()
    await check.release()

    try await waitUntil("one speech check answer") { await check.answered == 1 }
    try await waitUntil("one invalidated check in the status details") {
        await rig.recorder.statusDetails().contains { $0.contains("pending 0, invalidated 1") }
    }
    await rig.recorder.stop()
    #expect(rig.segments.isEmpty)
    #expect(rig.mediaFiles.isEmpty)
}

@Test func tenMinutesOfAQuietRoomWriteNothingAndNeverAskTheSpeechCheck() async throws {
    let check = FakeSpeechCheck(.speech)
    let rig = try SpeechRig(check: check)
    try await rig.recorder.start()
    let start = Date()

    rig.mic.push(TestAudio.silence(seconds: 300), startingAt: start)
    rig.mic.push(TestAudio.noise(seconds: 300, level: 0.002), startingAt: start + 300)
    rig.mic.push(TestAudio.syllables(seconds: 31), startingAt: start + 600)

    try await waitUntil("one clip in the handler") { rig.handler.chunks.count == 1 }
    await rig.recorder.stop()
    #expect(await check.asked == rig.segments.count)
    #expect(rig.handler.chunks.allSatisfy { $0.startedAt >= start + 598.9 })
}

@Test func aPauseAndResumeWhileTheSpeechCheckRunsDropsEveryChunkFromBeforeThePause()
    async throws
{
    let check = FakeSpeechCheck(.speech, holds: true)
    let rig = try SpeechRig(check: check)
    try await rig.recorder.start()
    rig.mic.push(TestAudio.syllables(seconds: 65), startingAt: Date().addingTimeInterval(-66))
    try await waitUntil("the speech check to begin") { await check.isWaiting }

    await rig.recorder.apply(RecordingState(paused: true))
    await rig.recorder.apply(RecordingState())
    await check.release()

    try await waitUntil("one speech check answer") { await check.answered == 1 }
    try await Task.sleep(for: .milliseconds(300))
    #expect(await check.asked == 1)
    #expect(rig.segments.isEmpty)
    await rig.recorder.stop()
    #expect(rig.segments.isEmpty)
    #expect(rig.mediaFiles.isEmpty)
    #expect(rig.handler.chunks.isEmpty)
}

@Test func aPauseAndResumeWhileALockIsSavingTheLastChunkDropsThatChunk() async throws {
    let check = FakeSpeechCheck(.speech, holds: true)
    let rig = try SpeechRig(check: check)
    try await rig.recorder.start()
    rig.mic.push(TestAudio.syllables(seconds: 10), startingAt: Date().addingTimeInterval(-11))
    try await waitUntil("the recorder to hold sound") { await rig.recorder.isHoldingAudio() }

    var away = RecordingState()
    away.isAway = true
    let locking = Task { [away] in await rig.recorder.apply(away) }
    try await waitUntil("the speech check to begin") { await check.isWaiting }
    let pausing = Task { await rig.recorder.apply(RecordingState(paused: true)) }
    try await waitUntil("the pause to be asked for") {
        rig.recorder.saveGate.discardRequests == 1
    }
    try await Task.sleep(for: .milliseconds(500))
    let resuming = Task { await rig.recorder.apply(RecordingState()) }
    try await Task.sleep(for: .milliseconds(500))
    await check.release()
    await locking.value
    await pausing.value
    await resuming.value

    #expect(await check.answered == 1)
    try await Task.sleep(for: .milliseconds(300))
    #expect(rig.segments.isEmpty)
    await rig.recorder.stop()
    #expect(rig.segments.isEmpty)
    #expect(rig.mediaFiles.isEmpty)
    #expect(rig.handler.chunks.isEmpty)
}

@Test func aPauseBetweenTwoChunksOfOnePieceKeepsOnlyWhatWasSavedBeforeIt() async throws {
    let check = FakeSpeechCheck(.speech, holds: true, onQuestion: 2)
    let rig = try SpeechRig(check: check)
    try await rig.recorder.start()
    rig.mic.pushInOnePiece(
        TestAudio.syllables(seconds: 95),
        startingAt: Date().addingTimeInterval(-96)
    )
    try await waitUntil("the speech check to begin") { await check.isWaiting }
    try await waitUntil("one clip in the handler") { rig.handler.chunks.count == 1 }
    #expect(rig.segments.count == 1)

    await rig.recorder.apply(RecordingState(paused: true))
    await check.release()

    try await waitUntil("two speech check answers") { await check.answered == 2 }
    try await Task.sleep(for: .milliseconds(300))
    #expect(await check.asked == 2)
    #expect(rig.segments.count == 1)
    #expect(rig.handler.chunks.count == 1)
    await rig.recorder.stop()
    #expect(rig.segments.count == 1)
}
