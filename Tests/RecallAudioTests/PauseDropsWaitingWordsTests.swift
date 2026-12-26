import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallAudio

private let savedSound = Float(0.5)
private let savedWords = "words saved before the pause"
private let earlierWords = "words from a clip saved before"
private let newWords = "words from the new clip"

private actor Listener: TranscriptionEngine {
    nonisolated let tier = HardwareTier.light
    private var holding = true
    private var held: [CheckedContinuation<Void, Never>] = []

    var isListeningToSavedClip: Bool { !held.isEmpty }

    func letGo() {
        holding = false
        let all = held
        held = []
        all.forEach { $0.resume() }
    }

    func prepare() async throws {}

    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        guard samples.allSatisfy({ $0 == savedSound }) else {
            return [TranscriptSegment(start: 0, end: 1, text: newWords)]
        }
        if holding { await withCheckedContinuation { held.append($0) } }
        return [TranscriptSegment(start: 0, end: 1, text: earlierWords)]
    }
}

struct PauseDropsWaitingWordsTests {
    enum Waiting: CaseIterable, Sendable {
        case beforeItIsHeard, afterItIsHeard
    }

    enum Pause: CaseIterable, Sendable {
        case never, whileTheMicrophoneIsOn, afterTheMicrophoneIsOff
    }

    @Test(arguments: Waiting.allCases, Pause.allCases)
    func aPauseDropsAClipWaitingForTheWordsAroundIt(
        _ waiting: Waiting,
        _ pause: Pause
    ) async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let database = context.database
        let (now, steady) = (Date(), ContinuousClock.now)
        let began = now - 40
        let finished = try insertAudioSegment(database, stream: .mic, startedAt: began - 30)
        try database.transcripts.insert(
            TranscriptRecord(
                audioSegmentID: finished.id,
                stream: .mic,
                startedAt: finished.startedAt,
                endedAt: finished.endedAt,
                text: savedWords
            )
        )
        let around = try insertAudioSegment(
            database,
            stream: waiting == .beforeItIsHeard ? .mic : .system,
            startedAt: began - 2
        )
        let before = Set([finished, around].compactMap(\.identity))
        func clips() throws -> Set<AudioSegment.Identity> {
            Set(
                try database.audioSegments.segments(from: .distantPast, to: .distantFuture)
                    .compactMap(\.identity)
            )
        }
        func words() throws -> [String] {
            try database.transcripts.segments(from: .distantPast, to: .distantFuture).map(\.text)
        }
        func files() -> [String] {
            (FileManager.default.enumerator(atPath: context.dataDirectory.path)?
                .compactMap { $0 as? String } ?? []).filter { $0.hasSuffix(".m4a.enc") }
        }

        let listener = Listener()
        let pipeline = TranscriptionPipeline(
            engine: listener,
            makeDiarizer: { _ in nil },
            database: database,
            storedAudio: FakeStoredAudio(level: savedSound)
        )
        let mic = FakeAudioInput()
        let recorder = AudioRecorder(
            context: context,
            chunkHandler: pipeline,
            inputs: [.mic: mic],
            options: AudioRecorderOptions(streams: [.mic]),
            timing: .fast,
            workFolder: context.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            recentClips: RecentClips(wallClock: { now }, steadyClock: { steady })
        )
        try await recorder.start()
        mic.push(TestAudio.syllables(seconds: 30.5), startingAt: began)
        let isWaiting = await eventually { await listener.isListeningToSavedClip }
        #expect(try clips().subtracting(before).count == 1)
        #expect(files().count == 1)

        if pause == .afterTheMicrophoneIsOff {
            var away = RecordingState()
            away.isAway = true
            await recorder.apply(away)
            #expect(try clips().subtracting(before).count == 1)
            #expect(files().count == 1)
        }
        let staying = Set(
            [finished, waiting == .beforeItIsHeard ? around : nil].compactMap(\.?.identity)
        )
        if pause != .never {
            await recorder.apply(RecordingState(paused: true))
            #expect(try clips() == staying)
            #expect(files().isEmpty)
        }
        await listener.letGo()
        await recorder.stop()
        await recorder.waitForChunkHandler()
        await pipeline.waitUntilIdle()

        #expect(isWaiting)
        #expect(try clips().isSuperset(of: pause == .never ? before : staying))
        #expect(try words().contains(savedWords))
        #expect(try words().contains(earlierWords) == (waiting == .beforeItIsHeard))
        #expect(try words().contains(newWords) == (pause == .never))
        #expect(try (clips() == staying) == (pause != .never))
        #expect(files().isEmpty == (pause != .never))
        if pause != .never {
            let remembered = pipeline.heardWords.lines().map(\.words.text)
            #expect(!remembered.contains { $0.contains("new clip") })
        }
    }
}
