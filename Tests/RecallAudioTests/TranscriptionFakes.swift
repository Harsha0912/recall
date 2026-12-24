import Foundation
import RecallAudio
import RecallCore
import RecallStorage

actor ScriptedEngine: TranscriptionEngine {
    nonisolated let tier = HardwareTier.light
    private let script: @Sendable ([Float]) throws -> [TranscriptSegment]
    private(set) var calls = 0
    private var held: Bool
    private var waiting: [CheckedContinuation<Void, Never>] = []
    let log: CallLog

    init(
        log: CallLog = CallLog(),
        held: Bool = false,
        script: @escaping @Sendable ([Float]) throws -> [TranscriptSegment]
    ) {
        self.log = log
        self.held = held
        self.script = script
    }

    func prepare() async throws {}

    func letGo() {
        held = false
        let all = waiting
        waiting = []
        all.forEach { $0.resume() }
    }

    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        calls += 1
        if held {
            await withCheckedContinuation { waiting.append($0) }
        }
        await log.add("engine")
        return try script(samples)
    }
}

actor GatedEngine: TranscriptionEngine {
    nonisolated let tier = HardwareTier.light
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var open = false
    private(set) var calls = 0
    private let hearsWords: Bool

    init(hearsWords: Bool = true) {
        self.hearsWords = hearsWords
    }

    func prepare() async throws {}

    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        if !open {
            await withCheckedContinuation { waiting.append($0) }
        }
        calls += 1
        guard hearsWords else { return [] }
        return [TranscriptSegment(start: 0, end: 1, text: "chunk \(calls)")]
    }

    var waitingCount: Int { waiting.count }

    func openGate() {
        open = true
        let all = waiting
        waiting = []
        all.forEach { $0.resume() }
    }
}

struct FixedDiarizer: Diarizer {
    let turns: [SpeakerTurn]
    var log = CallLog()

    func prepare() async throws {}

    func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
        await log.add("diarizer")
        return turns
    }
}

struct FailingDiarizer: Diarizer {
    struct Broken: Error {}
    func prepare() async throws { throw Broken() }
    func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] { [] }
}

struct FakeStoredAudio: StoredAudioReader {
    var level: Float = 0.2

    func samples(of segment: AudioSegment) throws -> [Float] {
        Array(repeating: level, count: AudioChunk.transcriptionSampleRate)
    }
}

actor CallLog {
    private(set) var events: [String] = []
    func add(_ event: String) { events.append(event) }
}

struct EngineFailed: Error {}

let loudSecond = [Float](repeating: 0.2, count: AudioChunk.transcriptionSampleRate)
let silentSecond = [Float](repeating: 0, count: AudioChunk.transcriptionSampleRate)

func makeTestDatabase() throws -> RecallDatabase {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-transcription-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return try RecallDatabase(
        databaseURL: folder.appendingPathComponent("recall.db"),
        keyStore: InMemoryKeyStore()
    )
}

func insertAudioSegment(
    _ database: RecallDatabase,
    stream: AudioStream = .system,
    startedAt: Date,
    seconds: TimeInterval = 1
) throws -> AudioSegment {
    try database.audioSegments.insert(
        AudioSegment(
            stream: stream,
            file: "media/audio/test/\(UUID().uuidString).m4a.enc",
            startedAt: startedAt,
            endedAt: startedAt.addingTimeInterval(seconds),
            bytes: 10
        )
    )
}
