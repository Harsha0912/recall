import Foundation
import RecallAudio
import RecallCore
import RecallStorage

/// Stand-ins for the real models, so CI can test the pipeline without
/// downloading anything.

/// Returns the segments `script` gives for each call, and remembers what
/// happened in `log` so tests can check the order.
actor ScriptedEngine: TranscriptionEngine {
    nonisolated let tier = HardwareTier.light
    private let script: @Sendable ([Float]) throws -> [TranscriptSegment]
    private(set) var calls = 0
    let log: CallLog

    init(
        log: CallLog = CallLog(),
        script: @escaping @Sendable ([Float]) throws -> [TranscriptSegment]
    ) {
        self.log = log
        self.script = script
    }

    func prepare() async throws {}

    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        calls += 1
        await log.add("engine")
        return try script(samples)
    }
}

/// An engine that waits at a gate before every chunk, so a test can let
/// the queue fill up and then release chunks one at a time.
actor GatedEngine: TranscriptionEngine {
    nonisolated let tier = HardwareTier.light
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var open = false
    private(set) var calls = 0

    func prepare() async throws {}

    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        if !open {
            await withCheckedContinuation { waiting.append($0) }
        }
        calls += 1
        return [TranscriptSegment(start: 0, end: 1, text: "chunk \(calls)")]
    }

    var waitingCount: Int { waiting.count }

    /// Lets every chunk through from now on.
    func openGate() {
        open = true
        let all = waiting
        waiting = []
        all.forEach { $0.resume() }
    }
}

/// Returns fixed turns, the same for every chunk.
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

/// Reads "saved" audio from memory: each segment gets one second of `level`.
struct FakeStoredAudio: StoredAudioReader {
    var level: Float = 0.2

    func samples(of segment: AudioSegment) throws -> [Float] {
        Array(repeating: level, count: AudioChunk.transcriptionSampleRate)
    }
}

/// Collects named events in order.
actor CallLog {
    private(set) var events: [String] = []
    func add(_ event: String) { events.append(event) }
}

struct EngineFailed: Error {}

/// One second of audio loud enough to count as sound.
let loudSecond = [Float](repeating: 0.2, count: AudioChunk.transcriptionSampleRate)
/// One second of digital silence.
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

/// Saves an audio segment row (no real file) and returns it with its ID.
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
