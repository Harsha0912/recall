import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing
import os

@testable import RecallAudio
@testable import RecallStorage

private let base = Date(timeIntervalSince1970: 5_000)
private let cue = Float(0.125)
private let secret = Float(0.25)
private let other = Float(0.5)
private let plain = Float(0.75)
private let quiet = Float(0.875)
private let modelErrors: [TranscriptionError] = [
    .modelUnavailable(model: "test", reason: "offline"),
    .modelUnreachable(model: "test", reason: "offline"),
    .modelNotLoaded(model: "test", reason: "short of memory"),
]

private actor Words: TranscriptionEngine {
    nonisolated let tier = HardwareTier.light
    private let before: @Sendable (Float, Int) throws -> Void
    private var heard: [Float: Int] = [:]
    private var holding: Set<Float>
    private var waiting: [(level: Float, go: CheckedContinuation<Void, Never>)] = []

    init(
        holding: Set<Float> = [],
        before: @escaping @Sendable (Float, Int) throws -> Void = { _, _ in }
    ) {
        self.holding = holding
        self.before = before
    }

    func isHolding(_ level: Float) -> Bool { waiting.contains { $0.level == level } }

    func letGo(_ level: Float) {
        let held = waiting.filter { $0.level == level }
        waiting.removeAll { $0.level == level }
        held.forEach { $0.go.resume() }
    }

    func prepare() async throws {}

    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        let level = samples[0]
        if holding.remove(level) != nil {
            await withCheckedContinuation { waiting.append((level, $0)) }
        }
        heard[level, default: 0] += 1
        try before(level, heard[level] ?? 0)
        return [TranscriptSegment(start: 0, end: 1, text: Self.text(of: level))]
    }

    private static func text(of level: Float) -> String {
        switch level {
        case cue: "my password is"
        case secret: "hunter2 then coffee"
        case plain: "orchard then coffee"
        default: "one moment"
        }
    }
}

private struct Stored: StoredAudioReader {
    let answer: Float

    func samples(of segment: AudioSegment) throws -> [Float] {
        let second = Int(segment.startedAt.timeIntervalSince(base).rounded())
        let level =
            switch second {
            case 5: quiet
            case 10: cue
            case 11: answer
            case 12, 16: plain
            default: other
            }
        return Array(repeating: level, count: 16_000)
    }
}

enum MissingWords: String, CaseIterable, Sendable {
    case nothingMissing, restartThenOlderClip, restartThenLiveClip, wordsFailedToSave
    case recoveredMuchLater, queueWasFull, clipBeforeFailed, deviceChanged, clipBeforePaused
    case clipBeforeDeletedAfterwards, spokenTwelveSecondsBefore, saidByTheOtherSide
    case firstClipOfACall, firstClipOfACallAfterTheMicrophone
}

enum LateClip: String, CaseIterable, Sendable {
    case cueInTheClipBefore, cueOnTheOtherSide
    case cueSavedEarlier, cueSavedEarlierOnTheOtherSide
    case outOfOrder, outOfOrderOnTheOtherSide
    case otherSideKeptTalking, otherSideKeptTalkingAndSaved
    case nothingKnownBefore

    fileprivate var cueIsOnTheOtherSide: Bool {
        switch self {
        case .cueOnTheOtherSide, .cueSavedEarlierOnTheOtherSide, .outOfOrderOnTheOtherSide,
            .otherSideKeptTalking, .otherSideKeptTalkingAndSaved:
            true
        default: false
        }
    }
}

extension MissingWords {
    fileprivate var otherClips: Int {
        switch self {
        case .recoveredMuchLater, .queueWasFull, .clipBeforePaused: 1
        default: 0
        }
    }

    fileprivate var answer: Float {
        switch self {
        case .clipBeforePaused, .spokenTwelveSecondsBefore, .firstClipOfACall: secret
        default: plain
        }
    }
}

enum OtherSide: String, CaseIterable, Sendable {
    case askedJustBefore, askedThenOneMore, askedThenTwoMore, outOfOrder, tenSecondsBefore
    case elevenSecondsBefore, nothingAsked

    fileprivate var lines: [(text: String, start: Double, end: Double)] {
        switch self {
        case .askedJustBefore: [("my password is", 18, 19)]
        case .askedThenOneMore: [("my password is", 15, 16), ("okay go on", 17, 18)]
        case .askedThenTwoMore:
            [("my password is", 13, 14), ("okay go on", 15, 16), ("one moment", 17, 18)]
        case .outOfOrder: [("okay go on", 17, 18), ("my password is", 15, 16)]
        case .tenSecondsBefore: [("my password is", 9, 10), ("okay go on", 17, 18)]
        case .elevenSecondsBefore: [("my password is", 8, 9), ("okay go on", 17, 18)]
        case .nothingAsked: [("see you there", 15, 16), ("okay go on", 17, 18)]
        }
    }

    fileprivate var hides: Bool {
        switch self {
        case .elevenSecondsBefore, .nothingAsked: false
        default: true
        }
    }
}

enum LateReply: String, CaseIterable, Sendable { case relaunch, pending, failure }

private final class Pauses: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    private let action = OSAllocatedUnfairLock<(@Sendable () async -> Void)?>(initialState: nil)

    var total: Int { count.withLock { $0 } }

    func onWait(_ body: @escaping @Sendable () async -> Void) { action.withLock { $0 = body } }

    func wait() async {
        count.withLock { $0 += 1 }
        await action.withLock { $0 }?()
    }
}

struct ClipStartTests {
    private struct Rig {
        let database: RecallDatabase
        let writer: RecallDatabase
        let folder: URL
        let pauses = Pauses()
        let answer: Float
        let lastMinute = PausedSpeech(pausedAt: base + 45)

        init(answer: Float = secret) throws {
            self.answer = answer
            folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("recall-clip-start-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let keys = InMemoryKeyStore()
            let url = folder.appendingPathComponent("recall.db")
            database = try RecallDatabase(databaseURL: url, keyStore: keys)
            writer = try RecallDatabase(databaseURL: url, keyStore: keys)
        }

        func pipeline(
            _ engine: Words,
            capacity: Int = 4,
            stretches: (any Diarizer)? = nil,
            retry: Duration = .seconds(60),
            now: @escaping @Sendable () -> Date = { Date() }
        ) -> TranscriptionPipeline {
            TranscriptionPipeline(
                engine: engine,
                makeDiarizer: { _ in nil },
                makeStretchDiarizer: { _ in stretches },
                database: database,
                storedAudio: Stored(answer: answer),
                queueCapacity: capacity,
                wait: { [pauses] _ in await pauses.wait() },
                modelRetry: retry,
                now: now
            )
        }

        func texts() throws -> [String] {
            try writer.transcripts.segments(from: .distantPast, to: .distantFuture).map(\.text)
        }

        func close() { try? FileManager.default.removeItem(at: folder) }

        func clip(_ level: Float, at second: Double, stream: AudioStream = .mic) throws
            -> AudioChunk
        {
            let segment = try insertAudioSegment(
                writer,
                stream: stream,
                startedAt: base + second
            )
            return AudioChunk(
                stream: stream,
                startedAt: base + second,
                samples: Array(repeating: level, count: 16_000),
                audioSegment: segment
            )
        }
    }

    @Test(arguments: MissingWords.allCases)
    func aPasswordAtTheStartOfAClipIsHidden(_ missing: MissingWords) async throws {
        let answer = missing.answer
        let rig = try Rig(answer: answer)
        defer { rig.close() }
        let writer = rig.writer
        var engine = Words()
        var pipeline = rig.pipeline(engine)
        func say(_ level: Float, at second: Double, stream: AudioStream = .mic) async throws {
            try await pipeline.handle(try rig.clip(level, at: second, stream: stream))
        }
        func idle() async { await pipeline.waitUntilIdle() }
        switch missing {
        case .nothingMissing:
            try await say(cue, at: 10)
            try await say(answer, at: 11)
        case .restartThenOlderClip:
            try await say(cue, at: 10)
            await idle()
            _ = try rig.clip(answer, at: 11)
            pipeline = rig.pipeline(engine)
            await pipeline.catchUp()
        case .restartThenLiveClip:
            try await say(cue, at: 10)
            await idle()
            pipeline = rig.pipeline(engine)
            try await say(answer, at: 11)
        case .wordsFailedToSave:
            rig.database.database.setBusyTimeout(milliseconds: 0)
            engine = Words { level, count in
                guard level == answer else { return }
                try writer.database.execute(count == 1 ? "BEGIN IMMEDIATE" : "COMMIT")
            }
            pipeline = rig.pipeline(engine)
            try await say(cue, at: 10)
            await idle()
            try await say(answer, at: 11)
        case .recoveredMuchLater:
            try await say(cue, at: 10)
            try await say(other, at: 60)
            await idle()
            _ = try rig.clip(answer, at: 11)
            await pipeline.catchUp()
        case .queueWasFull:
            engine = Words(holding: [cue])
            pipeline = rig.pipeline(engine, capacity: 1)
            let holding = engine
            try await say(cue, at: 10)
            try await waitUntil("the transcriber to hold the cue") { await holding.isHolding(cue) }
            try await say(other, at: 9)
            try await say(answer, at: 11)
            #expect(await pipeline.counts().deferred == 1)
            await engine.letGo(cue)
        case .clipBeforeFailed:
            engine = Words { level, count in
                if level == cue, count == 1 { throw CocoaError(.featureUnsupported) }
            }
            pipeline = rig.pipeline(engine)
            let first = try rig.clip(cue, at: 10)
            let second = try rig.clip(answer, at: 11)
            try await pipeline.handle(first)
            try await pipeline.handle(second)
        case .deviceChanged:
            try await say(cue, at: 10)
            await pipeline.finishStretches()
            var next = try rig.clip(answer, at: 13)
            next.startsNewStretch = true
            try await pipeline.handle(next)
        case .clipBeforePaused:
            engine = Words(holding: [other])
            pipeline = rig.pipeline(engine)
            let holding = engine
            try await say(other, at: 9)
            try await waitUntil("the transcriber to hold the other clip") {
                await holding.isHolding(other)
            }
            try await say(cue, at: 10)
            for dropped in await pipeline.discardWaiting(rig.lastMinute) {
                let id = try #require(dropped.id)
                try writer.audioSegments.delete(id: id, matchingFile: dropped.file)
            }
            await engine.letGo(other)
            await idle()
            try await say(answer, at: 14)
        case .clipBeforeDeletedAfterwards:
            try await say(cue, at: 10)
            await idle()
            _ = try writer.deleteRecords(from: base + 10, to: base + 10.9)
            try await say(answer, at: 11)
        case .spokenTwelveSecondsBefore:
            try await say(cue, at: 10)
            await idle()
            try await say(answer, at: 23)
        case .saidByTheOtherSide:
            try await say(cue, at: 10, stream: .system)
            await idle()
            try await say(answer, at: 11)
        case .firstClipOfACall:
            try await say(answer, at: 11, stream: .system)
        case .firstClipOfACallAfterTheMicrophone:
            try await say(cue, at: 10)
            await idle()
            try await say(answer, at: 11, stream: .system)
        }
        await idle()
        let texts = try rig.texts()
        #expect(texts.contains("[REDACTED:password] then coffee"))
        #expect(!texts.contains { $0.contains("hunter2") || $0.contains("orchard") })
        #expect(try writer.transcripts.search("hunter2").isEmpty)
        #expect(try writer.transcripts.search("orchard").isEmpty)
        #expect(texts.filter { $0 == "one moment" }.count == missing.otherClips)
    }

    @Test(arguments: [AudioStream.mic, .system])
    func aClipOnTheOtherSideThatNobodyIsWorkingOnIsHeardFirst(speaker: AudioStream) async throws {
        let rig = try Rig()
        defer { rig.close() }
        let pipeline = rig.pipeline(Words())
        let asker: AudioStream = speaker == .mic ? .system : .mic
        _ = try rig.clip(cue, at: 10, stream: asker)
        try await pipeline.handle(try rig.clip(plain, at: 12, stream: speaker))
        await pipeline.waitUntilIdle()
        #expect(rig.pauses.total == 0)
        #expect(try rig.texts() == ["[REDACTED:password] then coffee"])
        await pipeline.catchUp()
        await pipeline.waitUntilIdle()
        #expect(try rig.texts() == ["my password is", "[REDACTED:password] then coffee"])
    }

    private func reply(_ words: [String], to lines: [(text: String, start: Double, end: Double)])
        -> [String]
    {
        var labels = SpeakerLabels(stream: .mic)
        var previous: TranscriptRedactor.Spoken?
        let transcriber = ChunkTranscriber(engine: Words(), diarizer: nil)
        return transcriber.records(
            from: ChunkTranscriber.Heard(
                segments: words.enumerated().map { index, text in
                    TranscriptSegment(start: Double(index), end: Double(index) + 1, text: text)
                },
                speakerIDs: words.map { _ in nil }
            ),
            stream: .mic,
            startedAt: base + 20,
            audioEnd: .distantFuture,
            audioSegmentID: nil,
            labels: &labels,
            previous: &previous,
            around: lines.map { line in
                SpokenLine(
                    stream: .system,
                    startedAt: base + line.start,
                    words: TranscriptRedactor.Spoken(
                        redactedText: line.text,
                        endedAt: base + line.end
                    )
                )
            },
            wordsMayBeMissing: false
        ).map(\.text)
    }

    @Test(arguments: OtherSide.allCases)
    func aReplyIsMatchedWithWhatTheOtherSideJustSaid(_ said: OtherSide) {
        let expected = said.hides ? "[REDACTED:password] then coffee" : "orchard then coffee"
        #expect(reply(["orchard then coffee"], to: said.lines) == [expected])
    }

    @Test func olderLinesNeverHideACueForTheNextLine() {
        let asked = OtherSide.askedThenOneMore.lines
        #expect(reply(["password is"], to: asked) == ["password is"])
        #expect(reply(["Password", "is orchard"], to: asked).first == "Password")
        #expect(
            reply(["password is", "tulips"], to: asked)
                == ["password is", "[REDACTED:password]"]
        )
        #expect(
            reply(["monkey"], to: OtherSide.askedJustBefore.lines) == ["[REDACTED:password]"]
        )
    }

    @Test(arguments: LateReply.allCases, [AudioStream.mic, .system])
    func aLateReplyIsMatchedWithWhatTheOtherSideJustSaid(
        _ late: LateReply,
        speaker: AudioStream
    ) async throws {
        let rig = try Rig()
        defer { rig.close() }
        let asker: AudioStream = speaker == .mic ? .system : .mic
        let engine = Words { level, count in
            if level == plain, count == 1, late == .failure {
                throw CocoaError(.featureUnsupported)
            }
        }
        var pipeline = rig.pipeline(engine)
        let asked = [
            try rig.clip(cue, at: 10, stream: asker), try rig.clip(other, at: 13, stream: asker),
        ]
        if late != .pending {
            for chunk in asked {
                try await pipeline.handle(chunk)
                await pipeline.waitUntilIdle()
            }
        }
        let answer = try rig.clip(plain, at: 16, stream: speaker)
        if late == .failure {
            try await pipeline.handle(answer)
        } else {
            pipeline = rig.pipeline(engine)
            await pipeline.catchUp()
        }
        await pipeline.waitUntilIdle()
        #expect(try rig.texts().count == 3)
        #expect(try rig.texts().last == "[REDACTED:password] then coffee")
        #expect(try rig.writer.transcripts.search("orchard").isEmpty)
    }

    @Test(arguments: [
        ("password is", "[REDACTED:password] is", false),
        ("tulips my pin is", "[REDACTED:password] my pin is", true),
        ("orchard then coffee", "[REDACTED:password] then coffee", true),
        ("Password", "[REDACTED:password]", false),
        ("card, please", "[REDACTED:password] please", false),
        ("api_key = later", "[REDACTED:password] = later", false),
        ("pass\u{00AD}word is", "[REDACTED:password] is", false),
        ("is that tulips", "[REDACTED:password] that tulips", false),
        ("\u{E9}pin is", "[REDACTED:password] is", false),
        ("pin\u{200B}is", "[REDACTED:password]", false),
        ("tulips, then tulips", "[REDACTED:password] then tulips", true),
        ("one moment", "one moment", true),
    ])
    func hidingMoreMustKeepTheCueForTheNextLine(example: (String, String, Bool)) {
        #expect(TranscriptRedactor().carriesOn(example.0, in: example.1) == example.2)
    }

    @Test(arguments: [1, StreamWorker.mostWaits + 1])
    func aClipWaitsOnlySoLongForTheOtherSideToFinish(letGoAt: Int) async throws {
        let rig = try Rig()
        defer { rig.close() }
        let engine = Words(holding: [cue])
        let pipeline = rig.pipeline(engine)
        try await pipeline.handle(try rig.clip(cue, at: 10, stream: .system))
        try await waitUntil("the transcriber to hold the cue") { await engine.isHolding(cue) }
        rig.pauses.onWait { [pauses = rig.pauses, writer = rig.writer] in
            guard pauses.total == letGoAt else { return }
            await engine.letGo(cue)
            await waitUntilOrRecord("the cue's transcript") {
                (try? writer.transcripts.search("password").count) == 1
            }
        }
        let live = try rig.clip(plain, at: 12)
        try await pipeline.handle(live)
        let id = try #require(live.audioSegmentID)
        try await waitUntil("the live clip's transcript") {
            (try? rig.writer.transcripts.hasTranscript(
                audioSegmentID: id,
                from: live.startedAt,
                to: live.endedAt
            )) == true
        }
        #expect(rig.pauses.total == min(letGoAt, StreamWorker.mostWaits))
        await engine.letGo(cue)
        await pipeline.waitUntilIdle()
        #expect(try rig.texts() == ["my password is", "[REDACTED:password] then coffee"])
    }

    @Test func aClipOnTheOtherSideThatCannotBeHeardIsTriedOnce() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let tries = OSAllocatedUnfairLock(initialState: 0)
        let engine = Words { level, _ in
            guard level == cue else { return }
            tries.withLock { $0 += 1 }
            throw CocoaError(.featureUnsupported)
        }
        let pipeline = rig.pipeline(engine)
        _ = try rig.clip(cue, at: 10, stream: .system)
        try await pipeline.handle(try rig.clip(other, at: 13))
        await pipeline.waitUntilIdle()
        try await pipeline.handle(try rig.clip(secret, at: 15))
        await pipeline.waitUntilIdle()
        #expect(tries.withLock { $0 } == 1)
        #expect(rig.pauses.total == 0)
        #expect(try rig.texts() == ["one moment", "[REDACTED:password] then coffee"])
    }

    @Test func afterAFailureEarlierClipsAreHeardButNotSavedOutOfOrder() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let broken = OSAllocatedUnfairLock(initialState: true)
        let engine = Words { level, _ in
            if level == quiet, broken.withLock({ $0 }) { throw CocoaError(.featureUnsupported) }
        }
        let pipeline = rig.pipeline(engine)
        for (level, second) in [(quiet, 5.0), (cue, 10), (plain, 12)] {
            _ = try rig.clip(level, at: second)
        }
        try await pipeline.handle(try rig.clip(other, at: 14))
        await pipeline.waitUntilIdle()
        #expect(try rig.texts() == ["one moment"])
        broken.withLock { $0 = false }
        await pipeline.catchUp()
        await pipeline.waitUntilIdle()
        #expect(
            try rig.texts() == [
                "one moment", "my password is", "[REDACTED:password] then coffee", "one moment",
            ]
        )
    }

    @Test(arguments: [AudioStream.mic, .system], modelErrors)
    func aClipWaitsInLineWhileTheModelIsUnavailable(
        asker: AudioStream,
        error: TranscriptionError
    ) async throws {
        let rig = try Rig()
        defer { rig.close() }
        let engine = Words { level, count in
            guard level == cue, count == 1 else { return }
            throw error
        }
        let pipeline = rig.pipeline(engine)
        _ = try rig.clip(cue, at: 10, stream: asker)
        try await pipeline.handle(try rig.clip(plain, at: 12))
        await pipeline.waitUntilIdle()
        #expect(try rig.writer.transcripts.search("orchard").isEmpty)
        #expect(try rig.texts().contains("[REDACTED:password] then coffee"))
    }

    @Test(arguments: [AudioStream.mic, .system], modelErrors)
    func theFirstClipThatWorksAfterAnOutageBringsBackMuchOlderOnes(
        stream: AudioStream,
        error: TranscriptionError
    ) async throws {
        let rig = try Rig()
        defer { rig.close() }
        let isDown = OSAllocatedUnfairLock(initialState: true)
        let engine = Words { _, _ in
            if isDown.withLock({ $0 }) { throw error }
        }
        let pipeline = rig.pipeline(engine)
        pipeline.retryModel(whileRecording: true)
        defer { pipeline.retryModel(whileRecording: false) }
        for second in [100.0, 200] {
            try await pipeline.handle(try rig.clip(other, at: second, stream: stream))
            await pipeline.waitUntilIdle()
        }
        #expect(try rig.texts().isEmpty)
        isDown.withLock { $0 = false }
        try await pipeline.handle(try rig.clip(other, at: 300, stream: stream))
        try await waitUntil("three transcripts") { (try? rig.texts().count) == 3 }
    }

    @Test(.timeLimit(.minutes(20)), arguments: LateClip.allCases, [AudioStream.mic, .system])
    func aClipThatGetsItsWordsLateHidesWhatAPromptOneHides(
        _ late: LateClip,
        stream: AudioStream
    ) async throws {
        let rig = try Rig()
        defer { rig.close() }
        let isDown = OSAllocatedUnfairLock(initialState: false)
        let keepsOtherSideBusy = [.cueOnTheOtherSide, .outOfOrderOnTheOtherSide].contains(late)
        let engine = Words(holding: keepsOtherSideBusy ? [other] : []) { _, _ in
            if isDown.withLock({ $0 }) {
                throw TranscriptionError.modelUnreachable(model: "test", reason: "offline")
            }
        }
        let otherSide: AudioStream = stream == .mic ? .system : .mic
        let cueStream = late.cueIsOnTheOtherSide ? otherSide : stream
        var savedEarlier = 0
        if [.cueSavedEarlier, .cueSavedEarlierOnTheOtherSide].contains(late) {
            let before = rig.pipeline(engine)
            try await before.handle(try rig.clip(cue, at: 10, stream: cueStream))
            await before.waitUntilIdle()
            savedEarlier = 1
        }
        if late == .otherSideKeptTalkingAndSaved {
            let before = rig.pipeline(engine)
            for (level, second) in [(cue, 10.0), (other, 13)] {
                try await before.handle(try rig.clip(level, at: second, stream: cueStream))
                await before.waitUntilIdle()
            }
            savedEarlier = 2
        }
        #expect(try rig.texts().count == savedEarlier)

        isDown.withLock { $0 = true }
        let pipeline = rig.pipeline(engine, retry: .milliseconds(20))
        pipeline.retryModel(whileRecording: true)
        defer { pipeline.retryModel(whileRecording: false) }
        var waiting: [AudioChunk] = []
        switch late {
        case .cueInTheClipBefore, .cueOnTheOtherSide:
            waiting = [
                try rig.clip(cue, at: 10, stream: cueStream),
                try rig.clip(plain, at: 12, stream: stream),
            ]
        case .cueSavedEarlier, .cueSavedEarlierOnTheOtherSide:
            waiting = [try rig.clip(plain, at: 12, stream: stream)]
        case .outOfOrder, .outOfOrderOnTheOtherSide:
            waiting = [
                try rig.clip(plain, at: 12, stream: stream),
                try rig.clip(cue, at: 10, stream: cueStream),
            ]
        case .otherSideKeptTalking:
            waiting = [
                try rig.clip(cue, at: 10, stream: cueStream),
                try rig.clip(other, at: 13, stream: cueStream),
                try rig.clip(plain, at: 16, stream: stream),
            ]
        case .otherSideKeptTalkingAndSaved:
            waiting = [try rig.clip(plain, at: 16, stream: stream)]
        case .nothingKnownBefore:
            waiting = [try rig.clip(secret, at: 11, stream: stream)]
        }
        for chunk in waiting {
            try await pipeline.handle(chunk)
            await pipeline.waitUntilIdle()
        }
        #expect(try rig.texts().count == savedEarlier)

        if keepsOtherSideBusy {
            try await pipeline.handle(try rig.clip(other, at: 200, stream: otherSide))
            try await waitUntil("the transcriber to hold the other clip") {
                await engine.isHolding(other)
            }
        }
        isDown.withLock { $0 = false }
        let hidden = "[REDACTED:password] then coffee"
        if keepsOtherSideBusy {
            try await waitUntil("a first transcript") { (try? rig.texts().isEmpty) == false }
            #expect(try rig.texts() == [hidden])
            await engine.letGo(other)
        }
        let all = savedEarlier + waiting.count + (keepsOtherSideBusy ? 1 : 0)
        try await waitUntil("every transcript") { (try? rig.texts().count) == all }
        await pipeline.waitUntilIdle()
        #expect(try rig.texts().filter { $0 == hidden }.count == 1)
        #expect(try rig.writer.transcripts.search("orchard").isEmpty)
        #expect(try rig.writer.transcripts.search("hunter2").isEmpty)
    }

    @Test(.timeLimit(.minutes(20)), arguments: [AudioStream.mic, .system])
    func aTimedTryLeavesRecentClipsForTheNextOne(stream: AudioStream) async throws {
        let rig = try Rig()
        defer { rig.close() }
        let isDown = OSAllocatedUnfairLock(initialState: true)
        let engine = Words { _, _ in
            if isDown.withLock({ $0 }) {
                throw TranscriptionError.modelUnreachable(model: "test", reason: "offline")
            }
        }
        let clock = OSAllocatedUnfairLock(initialState: (time: base + 13, reads: 0))
        let pipeline = rig.pipeline(engine, retry: .milliseconds(20)) {
            clock.withLock {
                $0.reads += 1
                return $0.time
            }
        }
        pipeline.retryModel(whileRecording: true)
        defer { pipeline.retryModel(whileRecording: false) }
        try await pipeline.handle(try rig.clip(plain, at: 12, stream: stream))
        await pipeline.waitUntilIdle()

        isDown.withLock { $0 = false }
        let earlier = clock.withLock { $0.reads }
        try await waitUntil("three clock reads or a transcript") {
            clock.withLock { $0.reads } >= earlier + 3 || (try? rig.texts().isEmpty) == false
        }
        #expect(try rig.texts().isEmpty)

        let otherSide: AudioStream = stream == .mic ? .system : .mic
        try await pipeline.handle(try rig.clip(cue, at: 10, stream: otherSide))
        await pipeline.waitUntilIdle()
        #expect(try rig.texts() == ["my password is"])

        clock.withLock { $0.time = base + 73 }
        try await waitUntil("two transcripts") { (try? rig.texts().count) == 2 }
        #expect(try rig.texts() == ["my password is", "[REDACTED:password] then coffee"])
        #expect(try rig.writer.transcripts.search("orchard").isEmpty)
    }

    @Test func theClipJustBeforeIsHeardEvenAfterAnotherFails() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let engine = Words { level, _ in
            if level == quiet { throw CocoaError(.featureUnsupported) }
        }
        let pipeline = rig.pipeline(engine)
        _ = try rig.clip(quiet, at: 5)
        _ = try rig.clip(cue, at: 10)
        try await pipeline.handle(try rig.clip(plain, at: 12))
        await pipeline.waitUntilIdle()
        #expect(try rig.texts() == ["[REDACTED:password] then coffee"])
        #expect(pipeline.heardWords.lines().contains { $0.words.text == "my password is" })
        #expect(try rig.writer.transcripts.search("orchard").isEmpty)
    }

    @Test func clipsLeftBehindByOneFailureAreSavedSoonAfter() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let engine = Words { level, count in
            if level == quiet, count == 1 { throw CocoaError(.featureUnsupported) }
        }
        let pipeline = rig.pipeline(engine)
        await pipeline.catchUp()
        await pipeline.waitUntilIdle()
        for (level, second) in [(quiet, 5.0), (cue, 10), (plain, 12)] {
            _ = try rig.clip(level, at: second)
        }
        try await pipeline.handle(try rig.clip(other, at: 14))
        await pipeline.waitUntilIdle()
        #expect(
            try rig.texts() == [
                "one moment", "my password is", "[REDACTED:password] then coffee", "one moment",
            ]
        )
    }

    @Test func wordsHeardInAFileAreNotMixedWithSavedHistory() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try rig.writer.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: base + 10.2,
                endedAt: base + 11,
                text: "my password is [REDACTED:password]"
            )
        )
        let pipeline = rig.pipeline(Words())
        for (level, second) in [(cue, 10.0), (plain, 11)] {
            try await pipeline.handle(
                AudioChunk(
                    stream: .mic,
                    startedAt: base + second,
                    samples: Array(repeating: level, count: 16_000)
                )
            )
        }
        await pipeline.waitUntilIdle()
        #expect(try rig.writer.transcripts.search("orchard").isEmpty)
        #expect(try rig.texts().count == 3)
    }

    @Test func aDeleteLeavesOnlyCuesInMemory() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let pipeline = rig.pipeline(Words())
        for (level, second) in [(other, 5.0), (cue, 10), (plain, 12)] {
            try await pipeline.handle(try rig.clip(level, at: second))
        }
        await pipeline.waitUntilIdle()
        #expect(
            pipeline.heardWords.lines().map(\.words.text) == [
                "one moment", "my password is", "[REDACTED:password] then coffee",
            ]
        )
        await pipeline.discardBuffered()
        #expect(pipeline.heardWords.lines().map(\.words.text) == ["password is"])
    }

    @Test(arguments: [AudioStream.mic, .system])
    func wordsStillBeingHeardDuringADeleteAreNotKept(stream: AudioStream) async throws {
        let rig = try Rig()
        defer { rig.close() }
        let engine = Words(holding: [plain])
        let pipeline = rig.pipeline(engine)
        let clip = try rig.clip(plain, at: 12, stream: .system)
        if stream == .mic {
            try await pipeline.handle(try rig.clip(other, at: 14))
        } else {
            try await pipeline.handle(clip)
        }
        try await waitUntil("the transcriber to hold the plain clip") {
            await engine.isHolding(plain)
        }
        await pipeline.discardBuffered()
        await engine.letGo(plain)
        await pipeline.waitUntilIdle()
        #expect(!pipeline.heardWords.lines().contains { $0.words.text.contains("orchard") })
    }

    @Test func aPauseDoesNotStopSpeakersFromBeingNamed() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let engine = Words(holding: [quiet])
        let turns = [SpeakerTurn(start: 0, end: 20, speakerID: "one")]
        let pipeline = rig.pipeline(engine, stretches: FixedDiarizer(turns: turns))
        try await pipeline.handle(try rig.clip(other, at: 9))
        await pipeline.waitUntilIdle()
        try await pipeline.handle(try rig.clip(quiet, at: 9, stream: .system))
        try await waitUntil("the transcriber to hold the quiet clip") {
            await engine.isHolding(quiet)
        }
        rig.pauses.onWait { [writer = rig.writer, lastMinute = rig.lastMinute] in
            for clip in await pipeline.discardWaiting(lastMinute) {
                guard let id = clip.id else { continue }
                _ = try? writer.audioSegments.delete(id: id, matchingFile: clip.file)
            }
            await engine.letGo(quiet)
        }
        try await pipeline.handle(try rig.clip(plain, at: 10))
        await pipeline.waitUntilIdle()
        await pipeline.finishStretches()
        let rows = try rig.writer.transcripts.segments(from: .distantPast, to: .distantFuture)
        #expect(rows.count == 2)
        #expect(rows.first { $0.stream == .mic }?.speaker != nil)
    }

    @Test func aDroppedClipLeavesItsStretchAsItWas() throws {
        let rig = try Rig()
        defer { rig.close() }
        let first = try rig.clip(other, at: 10)
        let second = try rig.clip(plain, at: 11.5)
        var stretch = SpeechStretch(startedAt: first.startedAt)
        stretch.append(first)
        stretch.append(second)
        stretch.removeLast(try #require(first.audioSegment?.identity))
        #expect(stretch.sources.count == 2)
        stretch.removeLast(try #require(second.audioSegment?.identity))
        #expect(stretch.sources.map(\.id) == [first.audioSegmentID])
        #expect(stretch.samples == first.samples)
        #expect(stretch.endedAt == first.endedAt)
    }

    @Test func aPauseKeepsTheCueOfTheClipItDrops() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let engine = Words(holding: [quiet])
        let pipeline = rig.pipeline(engine)
        try await pipeline.handle(try rig.clip(quiet, at: 9, stream: .system))
        try await waitUntil("the transcriber to hold the quiet clip") {
            await engine.isHolding(quiet)
        }
        rig.pauses.onWait { [writer = rig.writer, lastMinute = rig.lastMinute] in
            for clip in await pipeline.discardWaiting(lastMinute) {
                guard let id = clip.id else { continue }
                _ = try? writer.audioSegments.delete(id: id, matchingFile: clip.file)
            }
            await engine.letGo(quiet)
        }
        try await pipeline.handle(try rig.clip(cue, at: 10))
        await pipeline.waitUntilIdle()
        #expect(rig.pauses.total == 1)
        try await pipeline.handle(try rig.clip(plain, at: 14))
        await pipeline.waitUntilIdle()
        #expect(try rig.texts() == ["one moment", "[REDACTED:password] then coffee"])
    }

    @Test func aPauseDropsAnOverflowClipThatIsWaiting() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let engine = Words(holding: [other, quiet])
        let pipeline = rig.pipeline(engine, capacity: 1)
        try await pipeline.handle(try rig.clip(other, at: 40))
        try await waitUntil("the transcriber to hold the other clip") {
            await engine.isHolding(other)
        }
        try await pipeline.handle(try rig.clip(other, at: 41))
        let overflow = try rig.clip(plain, at: 12)
        try await pipeline.handle(overflow)
        #expect(await pipeline.counts().deferred == 1)
        try await pipeline.handle(try rig.clip(quiet, at: 9, stream: .system))
        try await waitUntil("the transcriber to hold the quiet clip") {
            await engine.isHolding(quiet)
        }
        let dropped = OSAllocatedUnfairLock<Set<AudioSegment.Identity>>(initialState: [])
        rig.pauses.onWait { [lastMinute = rig.lastMinute] in
            let clips = await pipeline.discardWaiting(lastMinute)
            dropped.withLock { $0.formUnion(clips.compactMap(\.identity)) }
            await engine.letGo(quiet)
        }
        await engine.letGo(other)
        await pipeline.waitUntilIdle()
        #expect(dropped.withLock { $0 } == [try #require(overflow.audioSegment?.identity)])
        #expect(try rig.texts() == Array(repeating: "one moment", count: 3))
    }

    @Test func wordsThatArriveLateNeverChangeASavedLine() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let pipeline = rig.pipeline(Words())
        try await pipeline.handle(try rig.clip(other, at: 12))
        await pipeline.waitUntilIdle()
        let saved = try rig.writer.transcripts.segments(from: .distantPast, to: .distantFuture)
        _ = try rig.clip(cue, at: 10)
        await pipeline.catchUp()
        await pipeline.waitUntilIdle()
        let after = try rig.writer.transcripts.segments(from: .distantPast, to: .distantFuture)
        #expect(after.count == 2)
        #expect(after.filter { $0.id == saved.first?.id } == saved)
    }

    @Test func oneClipThatKeepsFailingDoesNotHoldUpTheNext() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let tries = OSAllocatedUnfairLock(initialState: 0)
        let engine = Words { level, _ in
            guard level == cue else { return }
            tries.withLock { $0 += 1 }
            throw CocoaError(.featureUnsupported)
        }
        let pipeline = rig.pipeline(engine)
        _ = try rig.clip(cue, at: 10)
        var clips: [AudioChunk] = []
        for second in [11.0, 13, 14, 15] {
            clips.append(try rig.clip(second == 11 ? secret : other, at: second))
        }
        for clip in clips { try await pipeline.handle(clip) }
        await pipeline.waitUntilIdle()
        #expect(tries.withLock { $0 } <= 8)
        #expect(
            try rig.texts() == ["[REDACTED:password] then coffee"]
                + Array(repeating: "one moment", count: 3)
        )
    }

    @Test func ordinaryWordsStayAfterARestart() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let pipeline = rig.pipeline(Words())
        try await pipeline.handle(try rig.clip(other, at: 9))
        try await pipeline.handle(try rig.clip(plain, at: 12))
        await pipeline.waitUntilIdle()
        #expect(try rig.texts() == ["one moment", "orchard then coffee"])
    }

    @Test(arguments: [AudioStream.mic, .system])
    func anOldClipHandledLateDoesNotReplaceTheLiveWords(stream: AudioStream) async throws {
        let rig = try Rig()
        defer { rig.close() }
        let pipeline = rig.pipeline(Words())
        try await pipeline.handle(try rig.clip(cue, at: 10, stream: stream))
        await pipeline.waitUntilIdle()
        _ = try rig.clip(other, at: 5, stream: stream)
        await pipeline.catchUp()
        await pipeline.waitUntilIdle()
        try await pipeline.handle(try rig.clip(plain, at: 12, stream: stream))
        await pipeline.waitUntilIdle()
        #expect(
            try rig.texts() == ["one moment", "my password is", "[REDACTED:password] then coffee"]
        )
    }

    @Test(arguments: [AudioStream.mic, .system])
    func theFirstClipThatWorksWaitsForAllTheClipsLeadingToIt(stream: AudioStream) async throws {
        let rig = try Rig()
        defer { rig.close() }
        let offline = OSAllocatedUnfairLock(initialState: true)
        let engine = Words { _, _ in
            guard offline.withLock({ $0 }) else { return }
            throw TranscriptionError.modelUnavailable(model: "test", reason: "offline")
        }
        let pipeline = rig.pipeline(engine)
        try await pipeline.handle(try rig.clip(other, at: -590, stream: stream))
        try await pipeline.handle(try rig.clip(cue, at: 10, stream: stream))
        await pipeline.waitUntilIdle()
        for (level, second) in [(plain, 12.0), (other, 21), (other, 30)] {
            try await pipeline.handle(try rig.clip(level, at: second, stream: stream))
            await pipeline.waitUntilIdle()
        }
        #expect(try rig.texts().isEmpty)
        offline.withLock { $0 = false }
        try await pipeline.handle(try rig.clip(other, at: 39, stream: stream))
        await pipeline.waitUntilIdle()
        await pipeline.catchUp()
        await pipeline.waitUntilIdle()
        #expect(
            try rig.texts() == ["one moment", "my password is", "[REDACTED:password] then coffee"]
                + Array(repeating: "one moment", count: 3)
        )
    }

    @Test func aClipWhoseFileCouldNotBeReadIsStillHeardLive() async throws {
        struct Unreadable: StoredAudioReader {
            func samples(of segment: AudioSegment) throws -> [Float] {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        let rig = try Rig()
        defer { rig.close() }
        let pipeline = TranscriptionPipeline(
            engine: Words(),
            makeDiarizer: { _ in nil },
            database: rig.database,
            storedAudio: Unreadable()
        )
        let live = try rig.clip(plain, at: 12)
        await pipeline.catchUp()
        await pipeline.waitUntilIdle()
        #expect(await pipeline.skippedSegments().count == 1)
        try await pipeline.handle(live)
        await pipeline.waitUntilIdle()
        #expect(try rig.texts() == ["orchard then coffee"])
    }

    @Test func aPauseDropsAClipThatIsWaitingForEarlierWords() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let engine = Words(holding: [cue])
        let pipeline = rig.pipeline(engine)
        _ = try rig.clip(cue, at: 10)
        let live = try rig.clip(plain, at: 12)
        try await pipeline.handle(live)
        try await waitUntil("the transcriber to hold the cue") { await engine.isHolding(cue) }
        let dropped = await pipeline.discardWaiting(rig.lastMinute)
        await engine.letGo(cue)
        await pipeline.waitUntilIdle()
        #expect(dropped == [try #require(live.audioSegment)])
        #expect(try rig.texts() == ["my password is"])
    }

    @Test(arguments: [
        ("hunter2 then coffee", "[REDACTED:password] then coffee"),
        ("Tr0ub4dor, thanks", "[REDACTED:password] thanks"),
        ("4812", "[REDACTED:password]"),
        ("48 12 please", "[REDACTED:password] please"),
        ("Four eight one two please", "[REDACTED:password] please"),
        ("2nd of May works", "2nd of May works"),
        ("3pm works", "3pm works"),
        ("10:30am works", "10:30am works"),
        ("10:30 works", "10:30 works"),
        ("42 people came", "42 people came"),
        ("One moment", "One moment"),
        ("orchard then coffee", "orchard then coffee"),
        ("", ""),
    ])
    func onlyAnOpeningThatLooksLikeAPasswordIsHidden(example: (String, String)) {
        #expect(TranscriptRedactor().maskOpening(of: example.0) == example.1)
    }
}
