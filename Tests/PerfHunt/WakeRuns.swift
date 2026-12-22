import Foundation
import RecallCore
import RecallEmbeddings
import RecallScreen

@testable import RecallAudio
@testable import RecallKit
@testable import RecallStorage

enum WakeRuns {
    static func run(_ name: String, seconds: Double) async throws {
        let folder = try scratch("wake")
        defer { try? FileManager.default.removeItem(at: folder) }
        var keep: [Any] = []
        var tasks: [Task<Void, Never>] = []
        switch name {
        case "nothing": break
        case "control":
            let control = RecordingControl(dataDirectory: folder)
            try control.write(RecordingState())
            keep.append(control.observe { _ in })
        case "update-poll":
            let box = UpdateNowBox(dataDirectory: folder)
            let source = DispatchSource.makeTimerSource(queue: .main)
            source.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(250))
            source.setEventHandler { _ = box.take(launch: UUID(), now: Date()) }
            source.resume()
            keep.append(source)
        case "text-active", "text-resting":
            let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
            var maker = ScreenMaker(.document)
            let feed = Feed()
            feed.current = maker.next(at: Date())
            nonisolated(unsafe) let pipeline = CapturePipeline(
                provider: feed,
                store: database.moments,
                exclusions: .defaults,
                shortestUpdateGap: 30
            )
            let idle: TimeInterval = name == "text-active" ? 0 : 60
            let source = ScreenTextSource(
                pipeline: pipeline,
                interval: 2,
                isTrusted: { true },
                secondsSinceInput: { idle }
            )
            try await source.start()
            keep += [database, source] as [Any]
        case "indexer":
            let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
            let indexer = EmbeddingIndexer(database: database, engine: HashEngine(), battery: .never)
            try await indexer.start()
            keep += [database, indexer] as [Any]
        case "mic-quiet":
            let context = try VideoRuns.context(folder, tier: .light)
            let mic = PushInput()
            let recorder = AudioRecorder(
                context: context,
                chunkHandler: TranscribingChunkHandler(context: context),
                inputs: [.mic: mic],
                options: AudioRecorderOptions(streams: [.mic]),
                watchesSleep: false
            )
            try await recorder.start()
            let batcher = AudioSampleBatcher(deliver: { mic.push($0.samples, at: $0.startedAt) })
            let piece = AudioRuns.quiet(1_365)
            let source = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "mic"))
            source.schedule(deadline: .now(), repeating: 0.0853)
            source.setEventHandler {
                batcher.add(AudioSamples(samples: piece, startedAt: Date(), heardAt: .now))
            }
            source.resume()
            keep += [source, recorder, context] as [Any]
        case "status-file":
            let first = AppStatus(
                pid: getpid(), version: "0", accessibilityTrusted: true, state: .recording,
                writtenAt: Date(), sources: (0..<8).map { "source \($0): recording, 120 frames kept" }
            )
            tasks.append(
                Task {
                    var status = first
                    var count = 0
                    while !Task.isCancelled {
                        count += 1
                        status.sources?[0] = "frames: \(count) received"
                        status.writtenAt = Date()
                        try? AppStatusFile.write(status, in: folder)
                        try? await Task.sleep(for: .seconds(2))
                    }
                }
            )
        default: throw CocoaError(.featureUnsupported)
        }
        try await Task.sleep(for: .seconds(4))
        let before = Usage.of()
        try await Task.sleep(for: .seconds(seconds))
        let after = Usage.of()
        let minutes = seconds / 60
        say(
            "wake \(name): cpu_pct \(f((after.cpu - before.cpu) / seconds * 100, 3)) "
                + "interrupt_wakes_per_min \(f((after.interruptWakes - before.interruptWakes) / minutes, 0)) "
                + "idle_wakes_per_min \(f((after.idleWakes - before.idleWakes) / minutes, 0)) "
                + "logical_KB_per_min \(f((after.logicalWrites - before.logicalWrites) * 1_000 / minutes)) "
                + "disk_KB_per_min \(f((after.diskWrites - before.diskWrites) * 1_000 / minutes))"
        )
        for task in tasks { task.cancel() }
        withExtendedLifetime(keep) {}
    }
}
