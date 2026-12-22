import Foundation
import RecallCore
import RecallStorage
import Testing
import os

@testable import RecallAudio

private let base = Date(timeIntervalSince1970: 5_000)
private let longWait: Double = 300

private actor Listener: TranscriptionEngine {
    nonisolated let tier = HardwareTier.light
    private var texts: [Int: String]
    private var broken: Set<Int>
    private var isDown = false
    private var holding: Set<Int> = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var calls: [Int: Int] = [:]

    init(_ texts: [Int: String] = [:], broken: Set<Int> = []) {
        self.texts = texts
        self.broken = broken
    }

    var total: Int { calls.values.reduce(0, +) }
    var isHolding: Bool { !waiting.isEmpty }

    func goDown(_ down: Bool) { isDown = down }
    func mend(_ clip: Int) { broken.remove(clip) }
    func hold(_ clip: Int) { holding.insert(clip) }

    func letGo() {
        waiting.forEach { $0.resume() }
        waiting = []
    }

    func prepare() async throws {}

    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        let clip = Int((samples[1] * 1_000).rounded())
        calls[clip, default: 0] += 1
        if holding.remove(clip) != nil { await withCheckedContinuation { waiting.append($0) } }
        if isDown || broken.contains(clip) { throw EngineFailed() }
        return [TranscriptSegment(start: 0, end: 1, text: texts[clip] ?? "words \(clip)")]
    }
}

private func samples(of clip: Int) -> [Float] {
    var samples = loudSecond
    samples[1] = Float(clip) / 1_000
    return samples
}

private final class Stored: StoredAudioReader {
    let unreadable = OSAllocatedUnfairLock<Set<Int>>(initialState: [])

    func samples(of segment: AudioSegment) throws -> [Float] {
        let clip = Int(segment.startedAt.timeIntervalSince(base).rounded())
        if unreadable.withLock({ $0.contains(clip) }) { throw CocoaError(.fileReadUnknown) }
        return RecallAudioTests.samples(of: clip)
    }
}

private struct Rig {
    let database: RecallDatabase
    let stored = Stored()

    init() throws { database = try makeTestDatabase() }

    func pipeline(
        _ engine: Listener,
        capacity: Int = 4,
        retry: Duration = .seconds(600)
    ) -> TranscriptionPipeline {
        TranscriptionPipeline(
            engine: engine,
            makeDiarizer: { _ in nil },
            database: database,
            storedAudio: stored,
            queueCapacity: capacity,
            wait: { _ in },
            modelRetry: retry
        )
    }

    @discardableResult
    func clip(_ second: Int) throws -> AudioChunk {
        let at = base + TimeInterval(second)
        var chunk = AudioChunk(stream: .mic, startedAt: at, samples: samples(of: second))
        chunk.audioSegment = try insertAudioSegment(database, stream: .mic, startedAt: at)
        return chunk
    }

    func pending() throws -> [Int] {
        try database.transcripts.pendingAudioSegments(limit: 1_000).map {
            Int($0.startedAt.timeIntervalSince(base).rounded())
        }
    }

    func texts() throws -> [String] {
        try database.transcripts.segments(from: .distantPast, to: .distantFuture).map(\.text)
    }
}

extension TranscriptionPipeline {
    fileprivate func again(_ times: Int = 1) async {
        for _ in 0..<times {
            await catchUp()
            await waitUntilIdle()
        }
    }
}

@Suite(.timeLimit(.minutes(20)))
struct LostSpeechTests {
    @Test func speechSavedWhileTranscriptionFailedGetsItsWordsOnceItWorks() async throws {
        let rig = try Rig()
        let engine = Listener()
        let pipeline = rig.pipeline(engine)
        await engine.goDown(true)
        for clip in 0..<30 {
            if clip == 20 { await engine.goDown(false) }
            try await pipeline.handle(try rig.clip(clip * 20))
            await pipeline.waitUntilIdle()
        }
        #expect(try rig.pending().isEmpty)
        #expect(try rig.texts() == (0..<30).map { "words \($0 * 20)" })
    }

    @Test(arguments: [0, 7, 19])
    func oneClipThatAlwaysFailsDoesNotHoldUpTheRest(bad: Int) async throws {
        let rig = try Rig()
        for clip in 0..<20 { try rig.clip(clip * 20) }
        let engine = Listener(broken: [bad * 20])
        for _ in 0..<2 {
            let pipeline = rig.pipeline(engine)
            await pipeline.again()
            #expect(try rig.pending() == [bad * 20])
        }
        await engine.mend(bad * 20)
        await rig.pipeline(engine).again()
        #expect(try rig.pending().isEmpty)
        #expect(try rig.texts() == (0..<20).map { "words \($0 * 20)" })
    }

    @Test func manyClipsThatAlwaysFailOnlySlowTheRestDown() async throws {
        let rig = try Rig()
        for clip in 0..<30 { try rig.clip(clip * 20) }
        let bad = Set((0..<10).map { $0 * 20 })
        let engine = Listener(broken: bad)
        let pipeline = rig.pipeline(engine)
        await pipeline.again()
        #expect(await engine.total == SetAside.mostFailuresInARow)
        await pipeline.again(4)
        #expect(try rig.pending() == bad.sorted())
        #expect(await engine.total <= 20 + 5 * 12)
    }

    @Test func clipsSetAsideDuringAnOutageAreNotStarvedByOnesThatAlwaysFail() async throws {
        let rig = try Rig()
        for clip in 0..<12 { try rig.clip(clip * 20) }
        let engine = Listener(broken: [0, 20, 40])
        let pipeline = rig.pipeline(engine)
        await engine.goDown(true)
        await pipeline.again(6)
        await engine.goDown(false)
        await pipeline.again(6)
        #expect(try rig.pending() == [0, 20, 40])
    }

    @Test func aBrokenEngineIsNotAskedForTheWholeBacklog() async throws {
        let rig = try Rig()
        for clip in 0..<200 { try rig.clip(clip * 4) }
        let engine = Listener()
        await engine.goDown(true)
        let pipeline = rig.pipeline(engine)
        await pipeline.again()
        #expect(await engine.total <= 2 * SetAside.mostFailuresInARow)
        #expect(try rig.pending().count == 200)
        await engine.goDown(false)
        await pipeline.again()
        #expect(try rig.pending().isEmpty)
    }

    @Test func aClipThatAlwaysFailsIsNotTriedForEveryNewOne() async throws {
        let rig = try Rig()
        let engine = Listener(broken: [0])
        let pipeline = rig.pipeline(engine)
        for clip in 0..<40 {
            try await pipeline.handle(try rig.clip(clip * 2))
            await pipeline.waitUntilIdle()
        }
        #expect(try rig.pending() == [0])
        #expect(await engine.calls[0, default: 0] <= 5)
    }

    @Test func retriesComeBackByThemselvesOnlyWhileRecording() async throws {
        let rig = try Rig()
        try rig.clip(0)
        let engine = Listener(broken: [0])
        let pipeline = rig.pipeline(engine, retry: .milliseconds(20))
        await pipeline.again()
        try await Task.sleep(for: .milliseconds(300))
        #expect(await engine.total == 1)
        pipeline.retryModel(whileRecording: true)
        #expect(await eventually(within: longWait) { await engine.total >= 3 })
        await engine.mend(0)
        #expect(await eventually(within: longWait) { (try? rig.pending().isEmpty) == true })
        pipeline.retryModel(whileRecording: false)
    }

    @Test func aFileThatCannotBeReadIsTriedAgainAndStopsNothing() async throws {
        let rig = try Rig()
        for clip in 0..<8 { try rig.clip(clip * 20) }
        rig.stored.unreadable.withLock { $0 = [0, 20, 40, 60] }
        let pipeline = rig.pipeline(Listener())
        await pipeline.again()
        #expect(try rig.pending() == [0, 20, 40, 60])
        rig.stored.unreadable.withLock { $0 = [] }
        await pipeline.again()
        #expect(try rig.pending().isEmpty)
    }
}

@Suite(.timeLimit(.minutes(20)))
struct HeldBackClipTests {
    private static let cue = "my password is"
    private static let secret = "orchard then coffee"
    private static let hidden = "[REDACTED:password] then coffee"
    private static let words = [10: cue, 11: secret, 12: "one moment"]

    private func rig() throws -> Rig {
        let rig = try Rig()
        for clip in [10, 11, 12] { try rig.clip(clip) }
        return rig
    }

    @Test func theClipAfterOneSetAsideWaitsAndIsHiddenOnceItsWordsAreKnown() async throws {
        let rig = try rig()
        let engine = Listener(Self.words, broken: [10])
        let pipeline = rig.pipeline(engine)
        await pipeline.again()
        #expect(try rig.pending() == [10, 11])
        #expect(try rig.texts() == ["one moment"])
        await engine.mend(10)
        await pipeline.again()
        #expect(try rig.texts() == [Self.cue, Self.hidden, "one moment"])
    }

    @Test func anOutageDoesNotUseUpTheTries() async throws {
        let rig = try rig()
        let engine = Listener(Self.words)
        let pipeline = rig.pipeline(engine)
        await engine.goDown(true)
        await pipeline.again(12)
        #expect(try rig.pending() == [10, 11, 12])
        await engine.goDown(false)
        await pipeline.again()
        #expect(try rig.texts() == [Self.cue, Self.hidden, "one moment"])
    }

    @Test func aRestartInBetweenStillWaits() async throws {
        let rig = try rig()
        let engine = Listener(Self.words, broken: [10])
        for _ in 0..<5 { await rig.pipeline(engine).again() }
        #expect(try rig.pending() == [10, 11])
        await engine.mend(10)
        await rig.pipeline(engine).again()
        #expect(try rig.texts() == [Self.cue, Self.hidden, "one moment"])
    }

    @Test func theWaitEndsAfterThreeTries() async throws {
        let rig = try rig()
        let engine = Listener(Self.words.merging([11: "hunter2 then coffee"]) { $1 }, broken: [10])
        let pipeline = rig.pipeline(engine)
        await pipeline.again(2)
        #expect(try rig.pending() == [10, 11])
        await pipeline.again()
        #expect(try rig.pending() == [10])
        #expect(try rig.texts() == [Self.hidden, "one moment"])
    }

    @Test func aNewClipDoesNotSaveTheHeldOneEarly() async throws {
        let rig = try rig()
        let engine = Listener(Self.words, broken: [10])
        let pipeline = rig.pipeline(engine)
        await pipeline.again()
        try await pipeline.handle(try rig.clip(13))
        await pipeline.waitUntilIdle()
        #expect(try rig.pending() == [10, 11])
        await engine.mend(10)
        await pipeline.again()
        #expect(try rig.texts() == [Self.cue, Self.hidden, "one moment", "words 13"])
    }

    @Test func aNewClipDoesNotCatchUpTheOneAfterASetAsideClip() async throws {
        let rig = try Rig()
        try rig.clip(10)
        let engine = Listener(Self.words, broken: [10])
        let pipeline = rig.pipeline(engine)
        await pipeline.again()
        try rig.clip(11)
        try await pipeline.handle(try rig.clip(12))
        await pipeline.waitUntilIdle()
        #expect(try rig.pending() == [10, 11])
        #expect(try rig.texts() == ["one moment"])
    }

    @Test func aPauseDropsOnlyClipsFromThisRun() async throws {
        let rig = try Rig()
        try rig.clip(0)
        let engine = Listener(Self.words, broken: [0, 10])
        let pipeline = rig.pipeline(engine, capacity: 1)
        await pipeline.again()
        await engine.hold(200)
        try await pipeline.handle(try rig.clip(200))
        #expect(await eventually(within: longWait) { await engine.isHolding })
        try await pipeline.handle(try rig.clip(300))
        let late = [try rig.clip(10), try rig.clip(11)]
        for chunk in late { try await pipeline.handle(chunk) }
        #expect(await pipeline.counts().deferred == 2)
        await engine.letGo()
        await pipeline.waitUntilIdle()
        #expect(try rig.pending() == [0, 10, 11])

        let dropped = await pipeline.discardWaiting()

        #expect(dropped == Set(late.compactMap(\.audioSegment?.identity)))
        await engine.mend(0)
        await engine.mend(10)
        await pipeline.again()
        #expect(try rig.pending() == [10, 11])
    }

    @Test func aDeleteOfTheClipSetAsideFreesTheHeldOne() async throws {
        let rig = try rig()
        let engine = Listener(Self.words.merging([11: "hunter2 then coffee"]) { $1 }, broken: [10])
        let pipeline = rig.pipeline(engine)
        await pipeline.again()
        _ = try rig.database.deleteRecords(from: base + 9.5, to: base + 10.5)
        await pipeline.discardBuffered()
        await pipeline.again()
        #expect(try rig.pending().isEmpty)
        #expect(try rig.texts() == [Self.hidden, "one moment"])
    }

    @Test func aDeleteOfTheHeldClipLeavesNothingOfItBehind() async throws {
        let rig = try rig()
        let engine = Listener(Self.words, broken: [10])
        let pipeline = rig.pipeline(engine)
        await pipeline.again()
        _ = try rig.database.deleteRecords(from: base + 11, to: base + 11.9)
        await pipeline.discardBuffered()
        await engine.mend(10)
        await pipeline.again()
        #expect(try rig.pending().isEmpty)
        #expect(try rig.texts().allSatisfy { !$0.contains("orchard") && !$0.contains("REDACTED") })
    }

    @Test func aClipAfterOneThatCannotBeReadDoesNotWait() async throws {
        let rig = try rig()
        rig.stored.unreadable.withLock { $0 = [10] }
        await rig.pipeline(Listener(Self.words)).again()
        #expect(try rig.pending() == [10])
        #expect(try rig.texts().count == 2)
    }

    @Test func aClipWellAfterOneSetAsideDoesNotWait() async throws {
        let rig = try Rig()
        for clip in [10, 30] { try rig.clip(clip) }
        await rig.pipeline(Listener(broken: [10])).again()
        #expect(try rig.pending() == [10])
    }
}
