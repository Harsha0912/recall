import Foundation
import RecallCore
import RecallStorage

@testable import RecallAudio

final class PushInput: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var send: (@Sendable (AudioSamples) -> Void)?
    func permission() -> AudioPermission { .granted }
    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws { lock.withLock { send = onSamples } }
    func stop() async { lock.withLock { send = nil } }
    func push(_ samples: [Float], at date: Date) {
        lock.withLock { send }?(AudioSamples(samples: samples, startedAt: date, heardAt: .now))
    }
}

enum AudioRuns {
    static func quiet(_ count: Int) -> [Float] {
        var random = Seeded(state: 5)
        return (0..<count).map { _ in (Float(random.next() % 1_000) / 1_000 - 0.5) * 0.002 }
    }

    static func speech(_ files: [String]) throws -> [Float] {
        try files.flatMap {
            try AudioFileReader.samples(from: URL(fileURLWithPath: $0)) + quiet(12_000)
        }
    }

    static func stages(_ files: [String]) async throws {
        let voice = try speech(files)
        let watch = PeakWatch()
        var last = Usage.of()
        func mark(_ name: String, seconds: Double = 0) {
            let now = Usage.of()
            var line = "stage \(name): footprint \(f(now.footprint)) MB (\(f(now.footprint - last.footprint))) peak \(f(watch.take())) MB cpu_s \(f(now.cpu - last.cpu, 2))"
            if seconds > 0 { line += " cpu_ms_per_audio_s \(f((now.cpu - last.cpu) * 1_000 / seconds))" }
            say(line)
            last = Usage.of()
        }
        let chunk = Array(voice.prefix(30 * 16_000))
        mark("start, \(voice.count / 16_000) s of speech")
        let check = SileroSpeechCheck()
        _ = await check.verdict(on: chunk)
        mark("speech check loaded")
        for _ in 0..<5 { _ = await check.verdict(on: chunk) }
        mark("speech check x5", seconds: 150)
        let engine = SpeechModels.engine(for: .heavy)
        try await engine.prepare()
        mark("transcriber loaded")
        for _ in 0..<5 { _ = try await engine.transcribe(samples: chunk) }
        mark("transcribe x5", seconds: 150)
        let mic = SpeechModels.liveDiarizer()
        _ = try await mic.speakerTurns(samples: chunk)
        mark("live speakers, first stream loaded")
        for _ in 0..<5 { _ = try await mic.speakerTurns(samples: chunk) }
        mark("live speakers x5", seconds: 150)
        let system = SpeechModels.liveDiarizer()
        _ = try await system.speakerTurns(samples: chunk)
        mark("live speakers, second stream loaded")
        var long: [Float] = []
        while long.count < 600 * 16_000 { long += voice }
        long = Array(long.prefix(600 * 16_000))
        mark("ten minutes of samples held")
        let offline = SpeechModels.offlineDiarizer()
        try await offline.prepare()
        mark("offline speakers loaded")
        for minutes in [1, 3, 10] {
            let part = Array(long.prefix(minutes * 60 * 16_000))
            _ = try await offline.speakerTurns(samples: part)
            mark("offline speakers \(minutes) min", seconds: Double(minutes) * 60)
        }
        try await Task.sleep(for: .seconds(15))
        mark("15 s later")
        withExtendedLifetime((mic, system, engine, check, offline)) {}
        watch.stop()
    }

    static func whole(_ files: [String], minutes: Int, relabels: Bool) async throws {
        let folder = try scratch("audio")
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = try VideoRuns.context(folder, tier: relabels ? .heavy : .light)
        let pipeline = TranscribingChunkHandler(context: context)
        let mic = PushInput()
        let recorder = AudioRecorder(
            context: context,
            chunkHandler: pipeline,
            inputs: [.mic: mic],
            options: AudioRecorderOptions(streams: [.mic]),
            watchesSleep: false,
            speechCheck: SileroSpeechCheck()
        )
        let voice = try speech(files)
        let watch = PeakWatch()
        try await recorder.start()
        let begin = Usage.of()
        let start = Date()
        var at = 0
        for minute in 0..<minutes {
            for second in 0..<60 {
                let samples = (0..<16_000).map { voice[(at + $0) % voice.count] }
                at += 16_000
                mic.push(samples, at: start.addingTimeInterval(Double(minute * 60 + second)))
            }
            try await Task.sleep(for: .milliseconds(300))
            await recorder.waitForChunkHandler()
            await pipeline.pipeline.waitUntilIdle()
            let now = Usage.of()
            say("whole relabel \(relabels) minute \(minute + 1): footprint \(f(now.footprint)) peak \(f(watch.take())) cpu_s \(f(now.cpu - begin.cpu))")
        }
        await recorder.stop()
        await pipeline.pipeline.finishStretches()
        await pipeline.pipeline.waitUntilIdle()
        let rows = try context.database.transcripts.segments(from: .distantPast, to: .distantFuture)
        let after = Usage.of()
        say("whole relabel \(relabels) end: footprint \(f(after.footprint)) peak \(f(watch.take())) rows \(rows.count) speakers \(Set(rows.compactMap(\.speaker)).count) \(await pipeline.pipeline.statusLine())")
        try await Task.sleep(for: .seconds(30))
        say("whole relabel \(relabels) 30 s later: footprint \(f(Usage.of().footprint)) lifetime_peak \(f(Usage.of().lifetimePeak))")
        watch.stop()
    }
}
