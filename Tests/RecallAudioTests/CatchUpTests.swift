import Foundation
import RecallProcessTestSupport
import os
import RecallAudio
import RecallCore
import RecallStorage
import Testing

private let start = Date(timeIntervalSince1970: 5_000)

private func echoEngine() -> ScriptedEngine {
    ScriptedEngine { _ in [TranscriptSegment(start: 0, end: 1, text: "words")] }
}

@Test func catchUpTranscribesEverySavedSegmentWithoutText() async throws {
    let database = try makeTestDatabase()
    let first = try insertAudioSegment(database, startedAt: start)
    let second = try insertAudioSegment(
        database,
        stream: .mic,
        startedAt: start.addingTimeInterval(5)
    )
    let pipeline = TranscriptionPipeline(
        engine: echoEngine(),
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: FakeStoredAudio()
    )

    await pipeline.catchUp()
    await pipeline.waitUntilIdle()

    #expect(await pipeline.counts().caughtUp == 2)
    #expect(try database.transcripts.pendingAudioSegments().isEmpty)
    let saved = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
    #expect(
        Set(saved.compactMap(\.audioSegmentID)) == Set([first.id, second.id].compactMap { $0 })
    )
    #expect(saved.first?.startedAt == start)
    #expect(saved.map(\.speaker) == [nil, nil])
}

@Test func catchUpSkipsSegmentsThatAreAlreadyTranscribed() async throws {
    let database = try makeTestDatabase()
    let done = try insertAudioSegment(database, startedAt: start)
    try database.transcripts.insert(
        TranscriptRecord(
            audioSegmentID: done.id,
            stream: .system,
            startedAt: start,
            endedAt: start.addingTimeInterval(1),
            text: "earlier"
        )
    )
    let engine = echoEngine()
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: FakeStoredAudio()
    )

    await pipeline.catchUp()
    await pipeline.waitUntilIdle()

    #expect(await engine.calls == 0)
}

@Test(arguments: [false, true])
func aLiveChunkTheCatchUpAlreadyDidIsNotTranscribedTwice(discardFirst: Bool) async throws {
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, startedAt: start)
    let engine = echoEngine()
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        makeStretchDiarizer: { _ in
            FixedDiarizer(turns: [SpeakerTurn(start: 0, end: 1, speakerID: "voice")])
        },
        database: database,
        storedAudio: FakeStoredAudio()
    )
    await pipeline.catchUp()
    await pipeline.waitUntilIdle()
    let before = try database.transcripts.segments(from: start, to: start + 1)
    var expected = try #require(before.first)
    #expect(expected.audioSegmentID == segment.id)
    #expect(expected.speaker == nil)
    if discardFirst { await pipeline.discardBuffered() }

    let chunk = AudioChunk(
        stream: .system,
        startedAt: start,
        samples: loudSecond,
        audioSegment: segment
    )
    try await pipeline.handle(chunk)
    await pipeline.waitUntilIdle()

    #expect(await engine.calls == 1)
    #expect(try database.transcripts.count() == 1)
    await pipeline.finishStretches()
    if !discardFirst { expected.speaker = "Speaker 1" }
    #expect(try database.transcripts.segments(from: start, to: start + 1) == [expected])
    #expect(await pipeline.counts().relabeled == (discardFirst ? 0 : 1))
}

@Test func aFullQueueLeavesSavedChunksOnDiskAndCatchesUpLater() async throws {
    let database = try makeTestDatabase()
    let engine = GatedEngine()
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: FakeStoredAudio(),
        queueCapacity: 2
    )

    for index in 0..<5 {
        let at = start.addingTimeInterval(Double(index))
        let segment = try insertAudioSegment(database, startedAt: at)
        let chunk = AudioChunk(
            stream: .system,
            startedAt: at,
            samples: loudSecond,
            audioSegment: segment
        )
        try await pipeline.handle(chunk)
        if index == 0 {
            try await waitUntil("one clip in the transcriber") { await engine.waitingCount > 0 }
        }
    }
    #expect(await pipeline.queuedCount() == 2)
    #expect(await pipeline.counts().deferred == 2)

    await engine.openGate()
    await pipeline.waitUntilIdle()

    let counts = await pipeline.counts()
    #expect(counts.transcribed == 3)
    #expect(counts.caughtUp == 2)
    #expect(try database.transcripts.pendingAudioSegments().isEmpty)
}

@Test func recoveryBeyondTheQueueStillRefinesTheOldestWaitingClip() async throws {
    let database = try makeTestDatabase()
    let first = try insertAudioSegment(database, stream: .mic, startedAt: start)
    for offset in 1...40 {
        _ = try insertAudioSegment(database, stream: .mic, startedAt: start + Double(offset))
    }
    let engine = echoEngine()
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        makeStretchDiarizer: { _ in
            FixedDiarizer(turns: [SpeakerTurn(start: 0, end: 1, speakerID: "voice")])
        },
        database: database,
        storedAudio: FakeStoredAudio()
    )
    await pipeline.catchUp()
    await pipeline.waitUntilIdle()
    let before = try database.transcripts.segments(from: start, to: start + 41)
    try #require(before.count == 41)
    #expect(before.allSatisfy { $0.speaker == nil })
    #expect(before[0].audioSegmentID == first.id)

    try await pipeline.handle(
        AudioChunk(stream: .mic, startedAt: start, samples: loudSecond, audioSegment: first)
    )
    await pipeline.finishStretches()
    var expected = before
    expected[0].speaker = "Speaker 1"
    #expect(try database.transcripts.segments(from: start, to: start + 41) == expected)
    #expect(await engine.calls == 41)
    #expect(await pipeline.counts().relabeled == 1)
}

@Test func aChunkWithoutSavedAudioWaitsForRoomInsteadOfBeingDropped() async throws {
    let database = try makeTestDatabase()
    let engine = GatedEngine()
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: nil,
        queueCapacity: 1
    )
    func chunk(_ index: Int) -> AudioChunk {
        AudioChunk(
            stream: .system,
            startedAt: start.addingTimeInterval(Double(index)),
            samples: loudSecond
        )
    }

    try await pipeline.handle(chunk(0))
    try await waitUntil("one clip in the transcriber") { await engine.waitingCount > 0 }
    try await pipeline.handle(chunk(1))
    let third = Task { try await pipeline.handle(chunk(2)) }
    try await Task.sleep(for: .milliseconds(50))
    #expect(await pipeline.queuedCount() == 1)

    await engine.openGate()
    try await third.value
    await pipeline.waitUntilIdle()

    #expect(await pipeline.counts().transcribed == 3)
    #expect(await pipeline.counts().deferred == 0)
}

@Test func anUnreadableSavedFileIsSkippedNotRetriedForever() async throws {
    struct BrokenAudio: StoredAudioReader {
        let missing: String

        func samples(of segment: AudioSegment) throws -> [Float] {
            guard segment.file != missing else { throw CocoaError(.fileNoSuchFile) }
            return loudSecond
        }
    }
    let database = try makeTestDatabase()
    let original = try insertAudioSegment(database, startedAt: start)
    let pipeline = TranscriptionPipeline(
        engine: echoEngine(),
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: BrokenAudio(missing: original.file)
    )

    await pipeline.catchUp()
    await pipeline.waitUntilIdle()

    #expect(await pipeline.counts().failed == 1)
    #expect(try database.transcripts.pendingAudioSegments().count == 1)

    _ = try database.deleteRecords(from: start, to: original.endedAt)
    let replacement = try insertAudioSegment(database, startedAt: start)
    try #require(replacement.id == original.id && replacement.file != original.file)
    await pipeline.catchUp()
    await pipeline.waitUntilIdle()
    #expect(await pipeline.counts().caughtUp == 1)
    #expect(try database.transcripts.pendingAudioSegments().isEmpty)
}

@Test func catchUpMarksSoundWithoutWordsDoneSoItIsNotTriedOnEveryLaunch() async throws {
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, startedAt: start)
    let engine = ScriptedEngine { _ in [] }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: FakeStoredAudio()
    )

    await pipeline.catchUp()
    await pipeline.waitUntilIdle()

    #expect(await pipeline.counts().emptyWithSound == 1)
    #expect(await engine.calls == 1)
    #expect(try database.transcripts.pendingAudioSegments().isEmpty)
    let saved = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.map(\.audioSegmentID) == [segment.id])
    #expect(saved.map(\.text) == [""])
}

@Test func aDeferredClipWithSoundButNoWordsStaysPendingForOneMoreTry() async throws {
    let database = try makeTestDatabase()
    let engine = GatedEngine(hearsWords: false)
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: FakeStoredAudio(),
        queueCapacity: 1
    )

    var segments: [AudioSegment] = []
    for index in 0..<3 {
        let at = start.addingTimeInterval(Double(index))
        let segment = try insertAudioSegment(database, startedAt: at)
        segments.append(segment)
        let chunk = AudioChunk(
            stream: .system,
            startedAt: at,
            samples: loudSecond,
            audioSegment: segment
        )
        try await pipeline.handle(chunk)
        if index == 0 {
            try await waitUntil("one clip in the transcriber") { await engine.waitingCount > 0 }
        }
    }
    #expect(await pipeline.counts().deferred == 1)

    await engine.openGate()
    await pipeline.waitUntilIdle()

    #expect(await engine.calls == 3)
    #expect(try database.transcripts.count() == 0)
    #expect(try database.transcripts.pendingAudioSegments().map(\.id) == segments.map(\.id))
}

@Test(arguments: [false, true], [false, true])
func aLateTranscriptCannotClaimAReplacementClip(live: Bool, hearsWords: Bool) async throws {
    let database = try makeTestDatabase()
    let original = try insertAudioSegment(database, startedAt: start)
    let engine = GatedEngine(hearsWords: hearsWords)
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: live ? nil : FakeStoredAudio()
    )
    if live {
        try await pipeline.handle(
            AudioChunk(
                stream: original.stream,
                startedAt: start,
                samples: loudSecond,
                audioSegment: original
            )
        )
    } else {
        await pipeline.catchUp()
    }
    try await waitUntil("one clip in the transcriber") { await engine.waitingCount == 1 }
    _ = try database.deleteRecords(from: start, to: original.endedAt)
    let replacement = try insertAudioSegment(database, startedAt: start)
    await engine.openGate()
    await pipeline.waitUntilIdle()

    try #require(original.id == replacement.id && original.file != replacement.file)
    let rows = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
    #expect(try database.transcripts.search("chunk 1").isEmpty)
    #expect(await pipeline.counts().failed == 0)
    #expect(await pipeline.skippedSegments().isEmpty)
    if live {
        #expect(rows.isEmpty)
        #expect(try database.transcripts.pendingAudioSegments() == [replacement])
    } else {
        #expect(await engine.calls == 2)
        #expect(rows.map(\.text) == [hearsWords ? "chunk 2" : ""])
        #expect(try database.transcripts.pendingAudioSegments().isEmpty)
    }
}

@Test(
    arguments: [false, true],
    [
        ("my password is", "hunter2 then coffee", "[REDACTED:password] then coffee"),
        ("password:", "correct horse battery", "[REDACTED:password]"),
        ("the pin is", "4812", "[REDACTED:pin]"),
        ("my card number is", "7812", "[REDACTED:card]"),
        ("the project is", "cedar", "cedar"),
    ]
)
func aLateResultPreservesMaskingWithoutSavingItsWords(
    cueInDeletedClip: Bool,
    example: (String, String, String)
) async throws {
    let database = try makeTestDatabase()
    let deleted = try insertAudioSegment(database, startedAt: start)
    let engine = ScriptedEngine { samples in
        let text: String
        if samples[0] == 0.5 {
            text = example.1
        } else {
            let late = samples[0] == 0.25
            if late { _ = try database.deleteRecords(from: start, to: deleted.endedAt) }
            text = late == cueInDeletedClip ? example.0 : "one moment"
        }
        return [TranscriptSegment(start: 0, end: 1, text: text)]
    }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: nil
    )
    for (index, sample) in [Float(0.125), 0.25, 0.5].enumerated() {
        try await pipeline.handle(
            AudioChunk(
                stream: .system,
                startedAt: start + Double(index - 1),
                samples: Array(repeating: sample, count: 16_000),
                audioSegment: index == 1 ? deleted : nil
            )
        )
    }
    await pipeline.waitUntilIdle()
    let rows = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
    #expect(rows.count == 2)
    #expect(rows.last?.text == example.2)
}

@Test func aFailedReadOfDeletedAudioDoesNotSkipTheReplacement() async throws {
    struct Reader: StoredAudioReader {
        let database: RecallDatabase
        let removed: AudioSegment

        func samples(of segment: AudioSegment) throws -> [Float] {
            guard segment == removed else { return loudSecond }
            _ = try database.deleteRecords(from: start, to: segment.endedAt)
            _ = try insertAudioSegment(database, startedAt: start)
            throw CocoaError(.fileNoSuchFile)
        }
    }
    let database = try makeTestDatabase()
    let original = try insertAudioSegment(database, startedAt: start)
    let pipeline = TranscriptionPipeline(
        engine: echoEngine(),
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: Reader(database: database, removed: original)
    )
    await pipeline.catchUp()
    await pipeline.waitUntilIdle()
    #expect(await pipeline.skippedSegments().isEmpty)
    #expect(await pipeline.counts().caughtUp == 1)
    #expect(try database.transcripts.search("words").count == 1)
}

@Test func twoSavesOfTheSameClipKeepOnlyTheFirst() throws {
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, startedAt: start)
    let id = try #require(segment.id)
    let saver = TranscriptSaver(database: database)
    func save(_ text: String) throws {
        let record = TranscriptRecord(
            audioSegmentID: id,
            stream: .system,
            startedAt: segment.startedAt,
            endedAt: segment.endedAt,
            text: text
        )
        try saver.save(
            [record],
            stream: .system,
            audioSegment: segment,
            startedAt: segment.startedAt,
            endedAt: segment.endedAt
        )
    }

    try save("from the app")
    try save("from recall transcribe --pending")

    let saved = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.map(\.text) == ["from the app"])
}

@Test func wordsForAClipReplaceAnEarlierEmptyDoneMarker() throws {
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, startedAt: start)
    let id = try #require(segment.id)
    let saver = TranscriptSaver(database: database)
    func save(_ texts: [String]) throws {
        let records = texts.map { text in
            TranscriptRecord(
                audioSegmentID: id,
                stream: .system,
                startedAt: segment.startedAt,
                endedAt: segment.endedAt,
                text: text
            )
        }
        try saver.save(
            records,
            stream: .system,
            audioSegment: segment,
            startedAt: segment.startedAt,
            endedAt: segment.endedAt
        )
    }

    try save([])
    try save(["words the app heard"])
    try save([])

    let saved = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.map(\.text) == ["words the app heard"])
}

@Test func twoConnectionsSavingTheSameClipsAtOnceKeepOneTranscriptEach() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-transcription-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("recall.db")
    let keys = InMemoryKeyStore()
    let app = try RecallDatabase(databaseURL: url, keyStore: keys)
    let command = try RecallDatabase(databaseURL: url, keyStore: keys)
    let savers = [TranscriptSaver(database: app), TranscriptSaver(database: command)]
    let segments = try (0..<100).map { index in
        try insertAudioSegment(app, startedAt: start.addingTimeInterval(Double(index)))
    }
    let failures = OSAllocatedUnfairLock(initialState: 0)

    for segment in segments {
        DispatchQueue.concurrentPerform(iterations: savers.count) { which in
            let record = TranscriptRecord(
                audioSegmentID: segment.id,
                stream: .system,
                startedAt: segment.startedAt,
                endedAt: segment.endedAt,
                text: "saver \(which)"
            )
            do {
                try savers[which].save(
                    [record],
                    stream: .system,
                    audioSegment: segment,
                    startedAt: segment.startedAt,
                    endedAt: segment.endedAt
                )
            } catch {
                failures.withLock { $0 += 1 }
            }
        }
    }

    let saved = try app.transcripts.segments(from: .distantPast, to: .distantFuture)
    #expect(failures.withLock { $0 } == 0)
    #expect(saved.count == segments.count)
    #expect(Set(saved.compactMap(\.audioSegmentID)) == Set(segments.compactMap(\.id)))
}
