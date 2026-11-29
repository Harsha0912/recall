import Foundation
import RecallCore
import RecallStorage

/// The path from a recorded chunk to a searchable transcript.
///
/// Each stream (mic and system audio) has its own worker, its own diarizer
/// and its own speaker names, so the two never block or confuse each other.
/// Both share one engine. `handle(_:)` only queues the chunk, so recording
/// never waits on a model; the work runs on the workers' own tasks, off the
/// main thread.
///
/// The recorder is expected to save each chunk as one audio segment before
/// handing it over. Then a chunk that cannot be transcribed now (queue full,
/// model not downloaded yet, Mac offline) is still on disk, and the worker
/// transcribes it from the saved file later.
public final class TranscriptionPipeline: AudioChunkHandler {
    /// How many chunks of one stream may wait in memory. With 30-second
    /// chunks that is two minutes of audio; the rest waits on disk.
    public static let defaultQueueCapacity = 4

    private let micWorker: StreamWorker
    private let systemWorker: StreamWorker

    /// - Parameters:
    ///   - makeDiarizer: Called once per stream. Return nil to skip speaker
    ///     labels for that stream.
    ///   - storedAudio: Reads saved audio for the catch-up. Nil turns the
    ///     catch-up off.
    public init(
        engine: any TranscriptionEngine,
        makeDiarizer: (AudioStream) -> (any Diarizer)?,
        database: RecallDatabase,
        storedAudio: (any StoredAudioReader)?,
        queueCapacity: Int = TranscriptionPipeline.defaultQueueCapacity,
        redactor: TranscriptRedactor = TranscriptRedactor()
    ) {
        func makeWorker(for stream: AudioStream) -> StreamWorker {
            StreamWorker(
                stream: stream,
                transcriber: ChunkTranscriber(
                    engine: engine,
                    diarizer: makeDiarizer(stream),
                    redactor: redactor
                ),
                saver: TranscriptSaver(database: database),
                storedAudio: storedAudio,
                capacity: queueCapacity
            )
        }
        micWorker = makeWorker(for: .mic)
        systemWorker = makeWorker(for: .system)
    }

    /// The pipeline the app runs: the engine for the context's tier, one
    /// FluidAudio diarizer per stream, and the context's database and media files.
    public convenience init(context: CaptureContext) {
        self.init(
            engine: SpeechModels.engine(for: context.tier),
            makeDiarizer: { _ in SpeechModels.diarizer() },
            database: context.database,
            storedAudio: EncryptedAudioReader(mediaFiles: context.mediaFiles)
        )
    }

    public func handle(_ chunk: AudioChunk) async throws {
        await worker(for: chunk.stream).submit(chunk)
    }

    /// Transcribes saved audio that has no transcript yet, on both streams,
    /// in the background.
    public func catchUp() async {
        for stream in AudioStream.allCases {
            await worker(for: stream).catchUp()
        }
    }

    /// Waits until every queued chunk and every pending segment is done.
    public func waitUntilIdle() async {
        for stream in AudioStream.allCases {
            await worker(for: stream).waitUntilIdle()
        }
    }

    /// What both streams have done since the pipeline started.
    public func counts() async -> TranscriptionCounts {
        var total = TranscriptionCounts()
        for stream in AudioStream.allCases {
            total = total.adding(await worker(for: stream).counts)
        }
        return total
    }

    /// How many chunks wait in memory right now, on both streams.
    public func queuedCount() async -> Int {
        var waiting = 0
        for stream in AudioStream.allCases {
            waiting += await worker(for: stream).queuedCount
        }
        return waiting
    }

    private func worker(for stream: AudioStream) -> StreamWorker {
        switch stream {
        case .mic: micWorker
        case .system: systemWorker
        }
    }
}
