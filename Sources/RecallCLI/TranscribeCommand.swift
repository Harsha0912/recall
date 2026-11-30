import ArgumentParser
import Foundation
import RecallAudio
import RecallCore
import RecallKeychain
import RecallKit
import RecallStorage

/// `recall transcribe meeting.m4a` prints who said what in an audio file.
/// `recall transcribe --pending` transcribes recorded audio that has no
/// transcript yet, for example because the Mac was offline when the model
/// had to download.
struct TranscribeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcribe",
        abstract: "Turn an audio file, or recorded audio that is still waiting, into text."
    )

    @OptionGroup var data: DataOptions

    @Argument(help: "An audio file AVFoundation can read: WAV, M4A, MP3, CAF, ...")
    var file: String?

    @Flag(help: "Transcribe recorded audio that has no transcript yet.")
    var pending = false

    @Flag(help: "Also save the transcript, so `recall transcript` can find it.")
    var save = false

    @Option(help: "Hardware tier: auto, light or heavy. Both run Parakeet v2 today.")
    var tier: TranscriptionTier = .auto

    @Flag(help: "Use Parakeet v3: 25 European languages, but less accurate in English.")
    var multilingual = false

    @Option(help: "Feed the file in chunks of this many seconds, the way the app does.")
    var chunkSeconds: Double?

    @Option(help: "Label speakers as the microphone (mic: you are \"Me\") or system audio.")
    var stream: AudioStream = .system

    @Flag(help: "Skip speaker labels.")
    var noSpeakers = false

    @Flag(help: "With --chunk-seconds: keep the live speaker labels, skip the offline pass.")
    var noRelabel = false

    @Flag(help: "Print JSON instead of text.")
    var json = false

    func validate() throws {
        if pending == (file != nil) {
            throw ValidationError("Give an audio file, or --pending, but not both.")
        }
        if let chunkSeconds, chunkSeconds < 1 {
            throw ValidationError("--chunk-seconds must be at least 1.")
        }
    }

    func run() async throws {
        let progress = DownloadProgressPrinter()
        let engine = SpeechModels.engine(
            for: tier.resolved(for: HardwareTier.current()),
            multilingual: multilingual,
            progress: progress.report
        )
        // A whole file is labelled in one go by the offline diarizer, which
        // is more accurate. Chunks use the live one, like the app.
        let wholeFile = !pending && chunkSeconds == nil
        let makeDiarizer: @Sendable () -> (any Diarizer)? = { [noSpeakers] in
            if noSpeakers {
                return nil
            }
            return wholeFile
                ? SpeechModels.offlineDiarizer(progress: progress.report)
                : SpeechModels.liveDiarizer(progress: progress.report)
        }
        let relabel = !noSpeakers && !noRelabel
        let makeStretchDiarizer: @Sendable () -> (any Diarizer)? = {
            relabel ? SpeechModels.offlineDiarizer(progress: progress.report) : nil
        }
        if pending {
            try await transcribePending(engine: engine, makeDiarizer: makeDiarizer)
        } else if let file {
            let transcriber = FileTranscriber(
                engine: engine,
                makeDiarizer: makeDiarizer,
                makeStretchDiarizer: makeStretchDiarizer
            )
            try await transcribe(URL(fileURLWithPath: file), with: transcriber)
        }
    }

    private func transcribe(_ url: URL, with transcriber: FileTranscriber) async throws {
        let samples = try AudioFileReader.samples(from: url)
        let startedAt = Self.recordingStart(of: url)
        let records = try await ModelOutputGuard.run {
            try await transcribeSamples(samples, startedAt: startedAt, with: transcriber)
        }
        if json {
            print(try TranscriptFormatter.json(records))
        } else {
            print(TranscriptFormatter.fileText(records, fileStart: startedAt))
        }
        if save {
            print("Saved \(records.count) segments.")
        }
    }

    private func transcribeSamples(
        _ samples: [Float],
        startedAt: Date,
        with transcriber: FileTranscriber
    ) async throws -> [TranscriptRecord] {
        let records: [TranscriptRecord]
        if let chunkSeconds {
            // The pipeline always saves. Without --save it saves into a
            // throwaway database that is deleted afterwards.
            let scratch = try ScratchDatabase(saveTo: save ? data.directory : nil)
            defer { scratch.remove() }
            records = try await transcriber.transcribeInChunks(
                samples,
                chunkSeconds: chunkSeconds,
                stream: stream,
                startedAt: startedAt,
                database: scratch.database
            )
        } else {
            records = try await transcriber.transcribeWhole(
                samples,
                stream: stream,
                startedAt: startedAt
            )
            if save {
                try TranscriptSaver(database: try RecallDatabase.open(in: data.directory))
                    .save(
                        records,
                        stream: stream,
                        audioSegmentID: nil,
                        startedAt: startedAt,
                        endedAt: startedAt
                    )
            }
        }
        return records
    }

    private func transcribePending(
        engine: any TranscriptionEngine,
        makeDiarizer: @escaping @Sendable () -> (any Diarizer)?
    ) async throws {
        guard let database = try RecallDatabase.openExisting(in: data.directory) else {
            print("No recordings yet.")
            return
        }
        let pipeline = TranscriptionPipeline(
            engine: engine,
            makeDiarizer: { _ in makeDiarizer() },
            database: database,
            storedAudio: EncryptedAudioReader(
                mediaFiles: LazyMediaFiles(
                    dataDirectory: data.directory,
                    keyStore: KeychainKeyStore()
                )
            )
        )
        try await ModelOutputGuard.run {
            await pipeline.catchUp()
            await pipeline.waitUntilIdle()
        }
        let counts = await pipeline.counts()
        print("Transcribed \(counts.caughtUp) waiting audio segments.")
        if counts.emptyWithSound > 0 {
            print(
                "\(counts.emptyWithSound) had sound but no text, so they stay waiting. "
                    + "That is expected for music or noise."
            )
        }
        if let lastError = counts.lastError, counts.failed > 0 {
            print("\(counts.failed) failed. The last error: \(lastError)")
            throw ExitCode.failure
        }
    }

    /// When the recording started: the file's creation date, which is
    /// usually when recording began, or now if the file system does not say.
    private static func recordingStart(of url: URL) -> Date {
        let values = try? url.resourceValues(forKeys: [.creationDateKey])
        return values?.creationDate ?? Date()
    }
}

extension TranscriptionTier: ExpressibleByArgument {}
extension AudioStream: ExpressibleByArgument {}
