import Foundation
import RecallAudio
import RecallCore
import RecallStorage

public struct FileTranscriber: Sendable {
    public let engine: any TranscriptionEngine
    public let makeDiarizer: @Sendable () -> (any Diarizer)?
    public let makeStretchDiarizer: @Sendable () -> (any Diarizer)?

    public init(
        engine: any TranscriptionEngine,
        makeDiarizer: @escaping @Sendable () -> (any Diarizer)?,
        makeStretchDiarizer: @escaping @Sendable () -> (any Diarizer)? = { nil }
    ) {
        self.engine = engine
        self.makeDiarizer = makeDiarizer
        self.makeStretchDiarizer = makeStretchDiarizer
    }

    public func transcribeWhole(
        _ samples: [Float],
        stream: AudioStream,
        startedAt: Date
    ) async throws -> [TranscriptRecord] {
        let transcriber = ChunkTranscriber(engine: engine, diarizer: makeDiarizer())
        let heard = try await transcriber.listen(to: samples)
        if let failure = heard.diarizerFailure {
            FileHandle.standardError.write(Data("No speaker labels: \(failure)\n".utf8))
        }
        var labels = SpeakerLabels(stream: stream)
        var previous: TranscriptRedactor.Spoken?
        let duration = Double(samples.count) / Double(AudioChunk.transcriptionSampleRate)
        return transcriber.records(
            from: heard,
            stream: stream,
            startedAt: startedAt,
            audioEnd: startedAt.addingTimeInterval(duration),
            audioSegmentID: nil,
            labels: &labels,
            previous: &previous
        )
    }

    public func transcribeInChunks(
        _ samples: [Float],
        chunkSeconds: Double,
        stream: AudioStream,
        startedAt: Date,
        database: RecallDatabase
    ) async throws -> [TranscriptRecord] {
        let pipeline = TranscriptionPipeline(
            engine: engine,
            makeDiarizer: { _ in makeDiarizer() },
            makeStretchDiarizer: { _ in makeStretchDiarizer() },
            database: database,
            storedAudio: nil
        )
        await pipeline.collectFileRows(for: stream)
        let rate = AudioChunk.transcriptionSampleRate
        let chunkLength = max(rate, Int(chunkSeconds * Double(rate)))
        var first = 0
        while first < samples.count {
            let boundary = first + min(chunkLength, samples.count - first)
            let last =
                samples.count - boundary < ParakeetEngine.minimumSamples
                ? samples.count : boundary
            let chunk = AudioChunk(
                stream: stream,
                startedAt: startedAt.addingTimeInterval(Double(first) / Double(rate)),
                samples: Array(samples[first..<last])
            )
            try await pipeline.handle(chunk)
            first = last
        }
        await pipeline.finishStretches()

        let counts = await pipeline.counts()
        if counts.emptyWithSound > 0 {
            let warning = "\(counts.emptyWithSound) chunks had sound but no text."
            FileHandle.standardError.write(Data("\(warning)\n".utf8))
        }
        if counts.failed > 0 {
            throw FileTranscriberError.chunksFailed(
                count: counts.failed,
                lastError: counts.lastError ?? "unknown error"
            )
        }
        let end = startedAt.addingTimeInterval(Double(samples.count) / Double(rate))
        let saved = await pipeline.fileRows(for: stream)
        return try database.transcripts.segments(from: startedAt, to: end)
            .filter(saved.containsAfterRelabeling)
    }
}

public enum FileTranscriberError: Error, LocalizedError {
    case chunksFailed(count: Int, lastError: String)

    public var errorDescription: String? {
        switch self {
        case .chunksFailed(let count, let lastError):
            return "\(count) chunks could not be transcribed. The last error: \(lastError)"
        }
    }
}
