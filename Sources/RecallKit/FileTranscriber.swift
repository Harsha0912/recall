import Foundation
import RecallAudio
import RecallCore
import RecallStorage

/// Transcribes an audio file for `recall transcribe <file>`.
///
/// Two ways: the whole file in one go, or cut into chunks and fed through
/// `TranscriptionPipeline` the way the app feeds live audio. The second is
/// how we check that chunking and speaker names hold up across chunks.
public struct FileTranscriber: Sendable {
    public let engine: any TranscriptionEngine
    /// Makes a new diarizer, or nil for no speaker labels. For a whole file
    /// this should be the offline diarizer; for chunks, the live one.
    public let makeDiarizer: @Sendable () -> (any Diarizer)?
    /// The offline diarizer that labels finished stretches again in the
    /// chunked run, or nil to keep the live labels.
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

    /// The whole file in one call to the engine and one to the diarizer.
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
        return transcriber.records(
            from: heard,
            stream: stream,
            startedAt: startedAt,
            audioSegmentID: nil,
            labels: &labels
        )
    }

    /// Cuts `samples` into chunks of `chunkSeconds` and hands them to a
    /// pipeline that saves into `database`. Returns the saved records.
    ///
    /// Throws the last error when any chunk failed, so a run full of errors
    /// does not look like a run full of silence.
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
        let rate = AudioChunk.transcriptionSampleRate
        let chunkLength = max(rate, Int(chunkSeconds * Double(rate)))
        for first in stride(from: 0, to: samples.count, by: chunkLength) {
            let last = min(samples.count, first + chunkLength)
            let chunk = AudioChunk(
                stream: stream,
                startedAt: startedAt.addingTimeInterval(Double(first) / Double(rate)),
                samples: Array(samples[first..<last])
            )
            try await pipeline.handle(chunk)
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
        return try database.transcripts.segments(from: startedAt, to: end)
            .filter { $0.stream == stream && !$0.text.isEmpty }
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
