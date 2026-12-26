import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallAudio

private struct ValueDiarizer: Diarizer {
    func prepare() async throws {}

    func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
        let rate = Double(AudioChunk.transcriptionSampleRate)
        var turns: [SpeakerTurn] = []
        var start = 0
        while start < samples.count {
            var end = start
            while end < samples.count, samples[end] == samples[start] {
                end += 1
            }
            if samples[start] != 0 {
                turns.append(
                    SpeakerTurn(
                        start: Double(start) / rate,
                        end: Double(end) / rate,
                        speakerID: "\(samples[start])"
                    )
                )
            }
            start = end
        }
        return turns
    }
}

private func second(_ value: Float) -> [Float] {
    [Float](repeating: value, count: AudioChunk.transcriptionSampleRate)
}

@Test func aGapBetweenChunksIsFilledWithSilence() {
    let base = Date(timeIntervalSince1970: 0)
    let first = AudioChunk(stream: .system, startedAt: base, samples: loudSecond)
    let next = AudioChunk(
        stream: .system,
        startedAt: base.addingTimeInterval(1.8),
        samples: loudSecond
    )
    var stretch = SpeechStretch(startedAt: first.startedAt)
    stretch.append(first)

    #expect(stretch.canTake(next))
    stretch.append(next)

    #expect(stretch.samples.count == 44_800)
    #expect(stretch.samples[16_000..<28_800].allSatisfy { $0 == 0 })
}

@Test func speakersAfterAGapLandOnTheRightRows() async throws {
    let database = try makeTestDatabase()
    let engine = ScriptedEngine { _ in [TranscriptSegment(start: 0, end: 1, text: "hello")] }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        makeStretchDiarizer: { _ in ValueDiarizer() },
        database: database,
        storedAudio: nil
    )
    let base = Date(timeIntervalSince1970: 0)

    for (seconds, value) in [(0.0, Float(0.3)), (1.8, Float(0.6)), (2.8, Float(0.3))] {
        let chunk = AudioChunk(
            stream: .system,
            startedAt: base.addingTimeInterval(seconds),
            samples: second(value)
        )
        try await pipeline.handle(chunk)
    }
    await pipeline.waitUntilIdle()
    await pipeline.finishStretches()

    let speakers = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
        .map(\.speaker)
    try #require(speakers.count == 3)
    #expect(speakers[0] != nil)
    #expect(speakers[0] == speakers[2])
    #expect(speakers[1] != nil)
    #expect(speakers[1] != speakers[0])
}

private actor RecordingDiarizer: Diarizer {
    private(set) var heard: [[Float]] = []

    func prepare() async throws {}

    func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
        heard.append(samples)
        return []
    }
}

@Test func eachStretchHandsRelabellingOnlyItsOwnSamples() async throws {
    let database = try makeTestDatabase()
    let engine = ScriptedEngine { _ in [TranscriptSegment(start: 0, end: 1, text: "hello")] }
    let diarizer = RecordingDiarizer()
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        makeStretchDiarizer: { _ in diarizer },
        database: database,
        storedAudio: nil
    )
    let base = Date(timeIntervalSince1970: 0)
    let parts: [(TimeInterval, Float)] = [(0, 0.1), (1, 0.2), (2, 0.3), (62, 0.4), (63, 0.5)]

    for (seconds, value) in parts {
        let chunk = AudioChunk(
            stream: .system,
            startedAt: base.addingTimeInterval(seconds),
            samples: second(value)
        )
        try await pipeline.handle(chunk)
    }
    await pipeline.waitUntilIdle()
    await pipeline.finishStretches()

    let heard = await diarizer.heard
    #expect(heard == [second(0.1) + second(0.2) + second(0.3), second(0.4) + second(0.5)])
}

private actor CountedVoices: Diarizer {
    private(set) var calls = 0
    private(set) var loads = 0
    private(set) var downloads = 0
    private let named: Bool

    init(named: Bool = true) { self.named = named }

    func prepare() async throws { loads += 1 }

    func downloadIfMissing() async throws { downloads += 1 }

    func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
        calls += 1
        return named ? [SpeakerTurn(start: 0, end: 600, speakerID: "voice")] : []
    }
}

@Test(arguments: [
    (lines: 0, named: true, passes: 0), (lines: 1, named: true, passes: 0),
    (lines: 1, named: false, passes: 1), (lines: 2, named: true, passes: 1),
])
func theSecondSpeakerPassRunsOnlyWhenItCanChangeAName(
    lines: Int,
    named: Bool,
    passes: Int
) async throws {
    let database = try makeTestDatabase()
    let live = CountedVoices(named: named)
    let offline = CountedVoices()
    let pipeline = TranscriptionPipeline(
        engine: ScriptedEngine { _ in
            (0..<lines).map {
                TranscriptSegment(start: Double($0) / 2, end: Double($0 + 1) / 2, text: "hello")
            }
        },
        makeDiarizer: { _ in live },
        makeStretchDiarizer: { _ in offline },
        database: database,
        storedAudio: nil
    )
    let start = Date(timeIntervalSince1970: 0)
    let samples = lines == 0 ? silentSecond : loudSecond

    try await pipeline.handle(AudioChunk(stream: .mic, startedAt: start, samples: samples))
    await pipeline.finishStretches()

    #expect(await offline.calls == passes)
    #expect(await offline.loads == passes)
    #expect(await offline.downloads == 1 - passes)
    #expect(await pipeline.counts().relabeledStretches == 1)
    let saved = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
        .filter { !$0.text.isEmpty }
    #expect(saved.map(\.speaker) == Array(repeating: "Speaker 1", count: lines))
}

@Test func theOfflineModelCountsAsDownloadedOnlyWhenEveryPartIsWhole() throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? files.removeItem(at: folder) }
    #expect(!FluidOfflineDiarizer.isDownloaded(in: folder))

    let models = ["Segmentation", "FBank", "Embedding", "PldaRho"].map {
        folder.appendingPathComponent("\($0).mlmodelc")
    }
    for model in models {
        let weights = model.appendingPathComponent("weights")
        try files.createDirectory(at: weights, withIntermediateDirectories: true)
        try Data().write(to: model.appendingPathComponent("coremldata.bin"))
    }
    let parameters = folder.appendingPathComponent("plda-parameters.json")
    #expect(!FluidOfflineDiarizer.isDownloaded(in: folder))
    try Data().write(to: parameters)
    #expect(FluidOfflineDiarizer.isDownloaded(in: folder))

    for model in models {
        let half = model.appendingPathComponent("weights/weight.bin.partial")
        try Data().write(to: half)
        #expect(!FluidOfflineDiarizer.isDownloaded(in: folder))
        try files.removeItem(at: half)

        let start = model.appendingPathComponent("coremldata.bin")
        try files.removeItem(at: start)
        #expect(!FluidOfflineDiarizer.isDownloaded(in: folder))
        try Data().write(to: start)
    }
    #expect(FluidOfflineDiarizer.isDownloaded(in: folder))
}

@Test func aLineOnItsOwnKeepsItsNameWhateverTheSecondPassHears() {
    let start = Date(timeIntervalSince1970: 2_000)
    let turns = [
        [], [SpeakerTurn(start: 0, end: 4, speakerID: "A")],
        [
            SpeakerTurn(start: 0, end: 1, speakerID: "A"),
            SpeakerTurn(start: 1, end: 4, speakerID: "B"),
        ],
        [SpeakerTurn(start: 3, end: 9, speakerID: "")],
    ]
    for name in ["Me", "Speaker 1", "Speaker 3"] {
        let line = TranscriptRecord(
            id: 1,
            stream: .mic,
            startedAt: start,
            endedAt: start + 4,
            speaker: name,
            text: "words"
        )
        #expect(!SpeakerRelabel.canChange([line]))
        for heard in turns {
            var labels = SpeakerLabels(stream: .mic)
            _ = labels.label(for: "live")
            let before = labels
            let changed = SpeakerRelabel.changedRecords(
                [line],
                turns: heard,
                stretchStart: start,
                labels: &labels
            )
            #expect(changed.isEmpty)
            #expect(labels == before)
        }
    }
}
