import ArgumentParser
import Foundation
import RecallAudio
import RecallCore
import RecallKit
import RecallScreen
import RecallStorage

/// `recall audio record --seconds 10 --stream mic` records through the same
/// `AudioRecorder` the app uses, into the data folder, then prints the rows
/// it saved. It ignores `recall pause`, because you asked for it directly.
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
    @OptionGroup var keys: KeychainOptions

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

    func run() throws {
        let directory = data.directory
        let keyStore = keys.keyStore
        let context = CaptureContext(
            config: try ConfigFile.load(dataDirectory: directory),
            hardware: HardwareTier.current(),
            database: try RecallDatabase.open(in: directory, keyStore: keyStore),
            mediaFiles: LazyMediaFiles(dataDirectory: directory, keyStore: keyStore)
        )
        let recorder = AudioRecorder(
            context: context,
            chunkHandler: ChunkPrinter(),
            options: AudioRecorderOptions(streams: stream.streams, keepsSilence: keepSilence),
            silencedApps: { [exclusions = context.config.exclusions] in
                await AudioPrivacySurvey.appsToSilence(exclusions: exclusions)
            }
        )
        let state = RecordingState(callMode: stream.streams.contains(.system))
        let startedAt = Date()
        print("Recording \(stream.rawValue) for \(seconds) seconds…")
        let status = try Blocking.run { [seconds] in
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
        print(rows.isEmpty ? "No clips saved (silence is not kept)." : "Saved clips:")
        for row in rows {
            print(Self.line(for: row))
        }
    }

    /// One saved row, for example "id 3  mic  12.4 s  37 KB  media/audio/…".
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

/// Prints one line per chunk the recorder hands over. Never prints audio.
private struct ChunkPrinter: AudioChunkHandler {
    func handle(_ chunk: AudioChunk) async throws {
        let seconds = String(format: "%.1f", chunk.duration)
        print("chunk: \(chunk.stream.rawValue), \(seconds) s, segment \(chunk.audioSegmentID ?? 0)")
    }
}
