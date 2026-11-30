import Foundation
import RecallCore
import RecallStorage

/// The path from a recorded chunk to a searchable transcript.
///
/// Each stream (mic and system audio) has its own worker, its own live
/// diarizer and its own speaker names, so the two never block or confuse each
/// other. Both share one engine and one offline diarizer. `handle(_:)` only queues the chunk, so recording
/// never waits on a model; the work runs on the workers' own tasks, off the
/// main thread.
///
/// The recorder is expected to save each chunk as one audio segment before
/// handing it over. Then a chunk that cannot be transcribed now (queue full,
/// model not downloaded yet, Mac offline) is still on disk, and the worker
/// transcribes it from the saved file later.
///
/// Speaker names come in two passes. Each chunk is named right away by the
/// live diarizer, which matches voices against those heard before. When a
/// stretch of continuous audio ends (a break between chunks, 10 minutes, or
/// `finishStretches()`), the offline diarizer labels the whole stretch at
/// once and the saved rows are renamed to match. See `SpeakerRelabel`.
public final class TranscriptionPipeline: AudioChunkHandler {
    /// How many chunks of one stream may wait in memory. With 30-second
    /// chunks that is two minutes of audio; the rest waits on disk.
    public static let defaultQueueCapacity = 4

    private let micWorker: StreamWorker
    private let systemWorker: StreamWorker

    /// - Parameters:
    ///   - makeDiarizer: The live diarizer, called once per stream. Return
    ///     nil to skip speaker labels for that stream.
    ///   - makeStretchDiarizer: The offline diarizer that labels finished
    ///     stretches again, called once per stream. Nil keeps the live names.
    ///   - storedAudio: Reads saved audio for the catch-up. Nil turns the
    ///     catch-up off.
    public init(
        engine: any TranscriptionEngine,
        makeDiarizer: (AudioStream) -> (any Diarizer)?,
        makeStretchDiarizer: (AudioStream) -> (any Diarizer)? = { _ in nil },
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
                stretchDiarizer: makeStretchDiarizer(stream),
                capacity: queueCapacity
            )
        }
        micWorker = makeWorker(for: .mic)
        systemWorker = makeWorker(for: .system)
    }

    /// The pipeline the app runs: the engine for the context's tier (v3 when
    /// `audio.multilingual` is on), one live FluidAudio diarizer per stream,
    /// one shared offline diarizer when the tier relabels speakers, and the
    /// context's database and media files.
    public convenience init(context: CaptureContext) {
        let offline =
            TierDefaults.forTier(context.tier).relabelsSpeakers
            ? SpeechModels.offlineDiarizer() : nil
        self.init(
            engine: SpeechModels.engine(
                for: context.tier,
                multilingual: context.config.audio.multilingual ?? false
            ),
            makeDiarizer: { _ in SpeechModels.liveDiarizer() },
            makeStretchDiarizer: { _ in offline },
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

    /// Waits for both queues to empty, then labels each stream's open
    /// stretch again. Call it when recording stops or pauses, and at the end
    /// of a file.
    public func finishStretches() async {
        for stream in AudioStream.allCases {
            await worker(for: stream).finishStretch()
        }
    }

    /// Drops the chunks waiting in memory and the open stretches, on both
    /// streams. The chunk being transcribed right now still finishes; if its
    /// audio was deleted, its transcript cannot point at it and is not saved.
    public func discardBuffered() async {
        for stream in AudioStream.allCases {
            await worker(for: stream).discardBuffered()
        }
    }

    /// Drops the chunks waiting on both streams, in memory and those left on
    /// disk this session, and returns their audio segment IDs. Pause calls
    /// it and deletes those clips. Open stretches stay, so the audio that
    /// was transcribed still gets its second pass of speaker names.
    public func discardWaiting() async -> [Int64] {
        var dropped: [Int64] = []
        for stream in AudioStream.allCases {
            dropped += await worker(for: stream).dropWaiting()
        }
        return dropped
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

    /// One short line for `recall status`, such as
    /// "12 chunks transcribed, 1 waiting, 1 empty with sound". `AudioRecorder`
    /// can put it in its own status line.
    public func statusLine() async -> String {
        let counts = await counts()
        var parts = ["\(counts.transcribed + counts.caughtUp) chunks transcribed"]
        let waiting = await queuedCount()
        if waiting > 0 {
            parts.append("\(waiting) waiting")
        }
        if counts.deferred > 0 {
            parts.append("\(counts.deferred) left on disk")
        }
        if counts.emptyWithSound > 0 {
            parts.append("\(counts.emptyWithSound) empty with sound")
        }
        if counts.failed > 0, let lastError = counts.lastError {
            parts.append("\(counts.failed) failed, last: \(lastError)")
        }
        return parts.joined(separator: ", ")
    }

    private func worker(for stream: AudioStream) -> StreamWorker {
        switch stream {
        case .mic: micWorker
        case .system: systemWorker
        }
    }
}
