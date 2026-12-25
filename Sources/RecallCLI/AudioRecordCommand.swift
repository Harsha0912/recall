import ArgumentParser
import Foundation
import RecallAudio
import RecallCore
import RecallKeychain
import RecallKit
import RecallScreen
import RecallStorage

struct AudioRecordCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "record",
        abstract: "Record audio for a few seconds and list the clips it saved."
    )

    enum StreamChoice: String, ExpressibleByArgument, CaseIterable {
        case mic, system, both

        var streams: Set<AudioStream> {
            switch self {
            case .mic: [.mic]
            case .system: [.system]
            case .both: [.mic, .system]
            }
        }
    }

    @OptionGroup var data: DataOptions

    @Option(help: "How long to record, in seconds (1 to 3600).")
    var seconds: Int

    @Option(help: "mic, system or both.")
    var stream: StreamChoice = .mic

    @Flag(help: "Keep silent audio too, to check a microphone in a quiet room.")
    var keepSilence = false

    func validate() throws {
        guard (1...3600).contains(seconds) else {
            throw ValidationError("--seconds must be between 1 and 3600.")
        }
    }

    func checkRecording(
        environment: [String: String],
        allowed: ([String: String]) -> Bool = VerificationLaunch.allowed(environment:)
    ) throws {
        guard let request = environment[VerificationLaunch.noMic] else { return }
        guard request == "1", stream == .system,
            data.dataDir == nil || data.dataDir == environment[DataDirectory.environmentKey],
            allowed(environment)
        else {
            throw ValidationError(
                "Microphone omission requires a verified isolated launch and --stream system."
            )
        }
    }

    func run() throws {
        try checkRecording(environment: ProcessInfo.processInfo.environment)
        let directory = data.directory
        let keyStore = KeychainKeyStore()
        let context = CaptureContext(
            config: try ConfigFile.load(dataDirectory: directory),
            hardware: HardwareTier.current(),
            database: try RecallDatabase.open(in: directory, keyStore: keyStore),
            mediaFiles: LazyMediaFiles(dataDirectory: directory, keyStore: keyStore)
        )
        let detection = BrowserDetection(config: context.config)
        let recorder = AudioRecorder(
            context: context,
            chunkHandler: ChunkPrinter(),
            options: AudioRecorderOptions(streams: stream.streams, keepsSilence: keepSilence),
            silencedApps: {
                [exclusions = context.config.exclusions, memory = WindowRecords()] in
                await SystemAudioPrivacy.silence(
                    exclusions: exclusions,
                    memory: memory,
                    detection: detection
                )
            },
            windowEvents: BrowserWindowEvents(
                host: LiveBrowserWatchHost(
                    detection: detection,
                    exclusions: context.config.exclusions
                )
            ),
            speechCheck: SileroSpeechCheck()
        )
        let state = RecordingState(callMode: stream.streams.contains(.system))
        let startedAt = Date()
        print("Recording \(stream.rawValue) for \(seconds) seconds…")
        let status = try RunLoopWait.run { [seconds] in
            try await recorder.start()
            await recorder.apply(state)
            try await Task.sleep(for: .seconds(seconds))
            let status = await recorder.statusLine()
            await recorder.stop()
            await recorder.waitForChunkHandler()
            return status
        }
        print("Status before stopping: \(status)")
        let rows = try context.database.audioSegments.segments(
            from: startedAt.addingTimeInterval(-1),
            to: .distantFuture
        )
        print(rows.isEmpty ? emptyNote : "Saved clips:")
        for row in rows {
            print(Self.line(for: row))
        }
    }

    var emptyNote: String {
        "No clips saved. The status above may say why."
            + (keepSilence ? "" : " Silence is not kept.")
    }

    static func line(for segment: AudioSegment) -> String {
        let seconds = segment.endedAt.timeIntervalSince(segment.startedAt)
        return [
            "id \(segment.id ?? 0)",
            segment.stream.rawValue,
            String(format: "%.1f s", seconds),
            "\(segment.bytes / 1024) KB",
            ISO8601DateFormatter().string(from: segment.startedAt),
            segment.file,
        ].joined(separator: "  ")
    }
}

private struct ChunkPrinter: AudioChunkHandler {
    func handle(_ chunk: AudioChunk) async throws {
        let seconds = String(format: "%.1f", chunk.duration)
        print("chunk: \(chunk.stream.rawValue), \(seconds) s, segment \(chunk.audioSegmentID ?? 0)")
    }
}
