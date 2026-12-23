import Foundation
import RecallCore
import RecallStorage

public final class TranscriptionPipeline: AudioChunkHandler {
    public static let defaultQueueCapacity = 4

    private let micWorker: StreamWorker
    private let systemWorker: StreamWorker
    let heardWords: HeardWords
    private let modelRetry: ModelRetry
    private let claims: ClipClaims

    public init(
        engine: any TranscriptionEngine,
        makeDiarizer: (AudioStream) -> (any Diarizer)?,
        makeStretchDiarizer: (AudioStream) -> (any Diarizer)? = { _ in nil },
        database: RecallDatabase,
        storedAudio: (any StoredAudioReader)?,
        queueCapacity: Int = TranscriptionPipeline.defaultQueueCapacity,
        redactor: TranscriptRedactor = TranscriptRedactor(),
        wait: @escaping @Sendable (TimeInterval) async -> Void = {
            try? await Task.sleep(for: .seconds($0))
        },
        modelRetry: Duration = .seconds(ParakeetEngine.retryDelay),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        let heardWords = HeardWords(redactor: redactor)
        self.heardWords = heardWords
        let retry = ModelRetry(first: modelRetry)
        let claims = ClipClaims()
        self.claims = claims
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
                capacity: queueCapacity,
                heardWords: heardWords,
                claims: claims,
                wait: wait,
                modelRetry: retry,
                now: now
            )
        }
        micWorker = makeWorker(for: .mic)
        systemWorker = makeWorker(for: .system)
        heardWords.join(micWorker)
        heardWords.join(systemWorker)
        self.modelRetry = retry
        retry.onReady { [weak micWorker, weak systemWorker] in
            Task { await micWorker?.catchUpSettled() }
            Task { await systemWorker?.catchUpSettled() }
        }
    }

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

    package func collectFileRows(for stream: AudioStream) async {
        await worker(for: stream).collectFileRows()
    }

    package func fileRows(for stream: AudioStream) async -> TranscribedRows {
        await worker(for: stream).fileRows ?? TranscribedRows()
    }

    public func catchUp() async {
        for stream in AudioStream.allCases {
            await worker(for: stream).catchUp()
        }
    }

    public func finishStretches() async {
        for stream in AudioStream.allCases {
            await worker(for: stream).finishStretch()
        }
    }

    public func retryModel(whileRecording: Bool) {
        modelRetry.setRecording(whileRecording)
    }

    public func discardBuffered() async {
        for stream in AudioStream.allCases {
            await worker(for: stream).discardBuffered()
        }
    }

    public func takeWaiting(_ clips: [AudioSegment]) -> [AudioSegment] {
        let taken = claims.take(clips)
        heardWords.keepCuesOnly(of: Set(taken.compactMap(\.identity)))
        return taken
    }

    public func takeWaiting(files: [String]) -> [String] { claims.take(files: files) }

    public func takeAllButKept(_ clips: [AudioSegment]) -> [AudioSegment] {
        let taken = claims.takeAllButKept(clips)
        heardWords.keepCuesOnly(of: Set(taken.compactMap(\.identity)))
        return taken
    }

    public func discardWaiting(_ speech: PausedSpeech) async -> [AudioSegment] {
        var dropped: [AudioSegment] = []
        for stream in AudioStream.allCases {
            dropped += await worker(for: stream).dropWaiting(speech)
        }
        heardWords.keepCuesOnly(of: Set(dropped.compactMap(\.identity)))
        return dropped
    }

    public func waitUntilIdle() async {
        for stream in AudioStream.allCases {
            await worker(for: stream).waitUntilIdle()
        }
    }

    public func counts() async -> TranscriptionCounts {
        var total = TranscriptionCounts()
        for stream in AudioStream.allCases {
            total = total.adding(await worker(for: stream).counts)
        }
        return total
    }

    public func skippedSegments() async -> Set<AudioSegment.Identity> {
        var skipped: Set<AudioSegment.Identity> = []
        for stream in AudioStream.allCases {
            skipped.formUnion(await worker(for: stream).skippedSegments)
        }
        return skipped
    }

    public func queuedCount() async -> Int {
        var waiting = 0
        for stream in AudioStream.allCases {
            waiting += await worker(for: stream).queuedCount
        }
        return waiting
    }

    public func statusLine() async -> String {
        let mic = await micWorker.statusCounts
        let system = await systemWorker.statusCounts
        let counts = mic.adding(system)
        var parts = ["\(counts.transcribed + counts.caughtUp) chunks transcribed"]
        if await micWorker.segmentInProgress != nil {
            parts.append("processing mic audio")
        }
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
        if mic.failed > 0, let lastError = mic.lastError {
            parts.append("\(mic.failed) failed, last: \(lastError)")
        }
        if system.failed > 0, let lastError = system.lastError {
            parts.append("\(system.failed) failed in system audio, last: \(lastError)")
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
