import Darwin
import Foundation
import RecallAudio
import RecallCore
import RecallStorage

private struct LineEngine: TranscriptionEngine {
    let tier = HardwareTier.heavy
    let lines: @Sendable ([Float]) -> Int

    func prepare() async throws {}

    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        let count = lines(samples)
        let length = Double(samples.count) / Double(AudioChunk.transcriptionSampleRate)
        return (0..<count).map {
            TranscriptSegment(
                start: length * Double($0) / Double(count),
                end: length * Double($0 + 1) / Double(count),
                text: "line \($0)"
            )
        }
    }
}

actor CountedDiarizer: Diarizer {
    private let inner: (any Diarizer)?
    private(set) var lengths: [Int] = []
    private(set) var looks: [Double] = []

    init(_ inner: (any Diarizer)?) { self.inner = inner }

    func downloadIfMissing() async throws {
        let start = Clock.wall()
        try await inner?.downloadIfMissing()
        looks.append((Clock.wall() - start) * 1_000)
    }

    func prepare() async throws { try await inner?.prepare() }

    func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
        lengths.append(samples.count)
        return try await inner?.speakerTurns(samples: samples)
            ?? [SpeakerTurn(start: 0, end: 700, speakerID: "voice")]
    }
}

enum SpeechProof {
    private static let rate = AudioChunk.transcriptionSampleRate

    static func run(_ part: String, work: URL) async throws {
        let setup = try SpeechSetup.read(from: work)
        switch part {
        case "speech-voices": try setup.makeVoices(in: work)
        case "speech-words": try await SpeechWords.conversation(work: work, setup)
        case "speech-one-remark": try await SpeechWords.remark(work: work, setup)
        case "speech-check": try await speechCheck(work, setup)
        case "speech-second-pass": try await secondPass(work, setup)
        case "speech-held": try await held(work, setup)
        default: throw CocoaError(.featureUnsupported)
        }
        print("METRIC peak_mb \(SpeechFolder.memory().highest)")
        let peaks = SpeechFolder.peaks()
        print("METRIC peak_own_mb \(peaks.own)")
        print("METRIC peak_neural_mb \(peaks.neural)")
    }

    private static func speechCheck(_ work: URL, _ setup: SpeechSetup) async throws {
        try SpeechFolder.useModels(["silero-vad"], from: work)
        let voices = try spoken(work, setup)
        var random = SeededRandom(state: setup.soundSeed)
        let talk = track(seconds: 300, voices: voices, gap: setup.talkPause, random: &random)
        let conversation = track(
            seconds: 300,
            voices: voices,
            gap: setup.conversationPause,
            random: &random
        )
        let keys = typing(seconds: 300, random: &random)
        let check = SileroSpeechCheck()
        try await SpeechFolder.waitUntilLoaded(check)
        guard await check.verdict(on: talk) == .speech else {
            throw CocoaError(.featureUnsupported)
        }
        var kept = 0
        for (name, sound) in [("talk", talk), ("conversation", conversation), ("typing", keys)] {
            let clips = chunks(sound)
            var verdicts: [SpeechVerdict] = []
            var times: [Double] = []
            for _ in 0..<5 {
                verdicts = []
                let start = Clock.processCPU()
                for clip in clips { verdicts.append(await check.verdict(on: clip.samples)) }
                times.append((Clock.processCPU() - start) * 1_000)
            }
            kept += verdicts.filter { $0 == .speech }.count
            print("METRIC \(name)_cpu_ms \(times.sorted()[2])")
            print("ANSWER \(name) \(verdicts.map { "\($0)" }.joined(separator: " "))")
        }
        print("METRIC clips_kept \(kept)")
        for level in [Float(0.1), 0.02, 0.005] {
            var verdicts: [SpeechVerdict] = []
            for start in stride(from: 0, to: conversation.count, by: 3 * rate) {
                let part = conversation[start..<min(start + 5 * rate, conversation.count)]
                verdicts.append(await check.verdict(on: part.map { $0 * level }))
            }
            print("ANSWER at \(level) \(verdicts.map { "\($0)" }.joined(separator: " "))")
        }
    }

    private static func secondPass(_ work: URL, _ setup: SpeechSetup) async throws {
        try SpeechFolder.useModels(["speaker-diarization"], from: work)
        let voices = try spoken(work, setup)
        let second = CountedDiarizer(SpeechModels.offlineDiarizer())
        let database = try DatabaseBench.open(SpeechFolder.history(in: work))
        let lines = Dictionary(
            zip(voices.map { padded($0).count }, setup.sentences.map(\.lines)),
            uniquingKeysWith: { first, second in first == second ? first : 0 }
        )
        guard !lines.values.contains(0) else {
            throw SpeechSetup.Invalid(description: "equally long sentences differ in lines")
        }
        let pipeline = TranscriptionPipeline(
            engine: LineEngine { lines[$0.count] ?? 1 },
            makeDiarizer: { _ in SpeechModels.liveDiarizer() },
            makeStretchDiarizer: { _ in second },
            database: database,
            storedAudio: nil
        )
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let written = SpeechFolder.memory().written
        let wall = Clock.wall()
        let cpu = Clock.processCPU()
        for (index, voice) in voices.enumerated() {
            try await pipeline.handle(
                AudioChunk(
                    stream: .mic,
                    startedAt: start.addingTimeInterval(Double(index) * 60),
                    samples: padded(voice)
                )
            )
            await pipeline.waitUntilIdle()
        }
        await pipeline.finishStretches()
        print("METRIC remarks_cpu_ms \((Clock.processCPU() - cpu) * 1_000)")
        print("METRIC remarks_wall_ms \((Clock.wall() - wall) * 1_000)")
        print("METRIC remarks_written_mb \(SpeechFolder.memory().written - written)")
        let lengths = await second.lengths
        print("METRIC second_passes \(lengths.count)")
        let looks = await second.looks
        print("METRIC looks \(looks.count)")
        print("METRIC longest_look_ms \(looks.max() ?? 0)")
        print("METRIC two_line_passes \(lengths.filter { lines[$0] == 2 }.count)")
        try answer(database)
    }

    private static func held(_ work: URL, _ setup: SpeechSetup) async throws {
        let database = try DatabaseBench.open(SpeechFolder.history(in: work))
        let second = CountedDiarizer(nil)
        let pipeline = TranscriptionPipeline(
            engine: LineEngine { _ in 2 },
            makeDiarizer: { _ in nil },
            makeStretchDiarizer: { _ in second },
            database: database,
            storedAudio: nil
        )
        try await tenMinutes(to: pipeline, seed: setup.noiseSeed)
        print("METRIC talk_highest_mb \(SpeechFolder.memory().highest)")
        try await Task.sleep(for: .seconds(60))
        print("METRIC held_mb \(SpeechFolder.memory().now)")
        await pipeline.finishStretches()
        let heard = await second.lengths.reduce(0, +)
        print("METRIC sound_read \(Double(heard) / Double(rate))")
        try answer(database)
    }

    private static func tenMinutes(
        to pipeline: TranscriptionPipeline,
        seed: UInt64
    ) async throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let length = 24
        for index in 0..<25 {
            if [8, 16].contains(index) { try await Task.sleep(for: .seconds(60)) }
            var random = SeededRandom(state: seed &+ UInt64(index))
            let samples = (0..<(length * rate)).map { _ in
                Float(random.next() >> 40) / Float(1 << 24) - 0.5
            }
            try await pipeline.handle(
                AudioChunk(
                    stream: .mic,
                    startedAt: start.addingTimeInterval(Double(index * length)),
                    samples: samples
                )
            )
            await pipeline.waitUntilIdle()
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    private static func answer(_ database: RecallDatabase) throws {
        let rows = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
        var voices: [String] = []
        let names = rows.map { row in
            guard let speaker = row.speaker else { return "\(row.text)=none" }
            if !voices.contains(speaker) { voices.append(speaker) }
            return "\(row.text)=\(voices.firstIndex(of: speaker) ?? 0)"
        }
        print("ANSWER " + names.joined(separator: " "))
    }

    private static func chunks(_ sound: [Float]) -> [AudioChunk] {
        var chunker = AudioChunker(stream: .mic)
        let clips = chunker.append(sound, startingAt: Date(timeIntervalSince1970: 1_800_000_000))
        return clips + [chunker.finish()].compactMap { $0 }
    }

    private static func padded(_ voice: [Float]) -> [Float] {
        [Float](repeating: 0, count: rate) + voice + [Float](repeating: 0, count: 3 * rate)
    }

    private static func spoken(_ work: URL, _ setup: SpeechSetup) throws -> [[Float]] {
        try setup.sentences.map {
            try SpeechSetup.samples(of: $0.text, by: setup.voice, in: work)
        }
    }

    private static func quietRoom(seconds: Int, random: inout SeededRandom) -> [Float] {
        (0..<(seconds * rate)).map { _ in
            (Float(random.next() >> 40) / Float(1 << 24) - 0.5) * 0.002
        }
    }

    private static func track(
        seconds: Int,
        voices: [[Float]],
        gap: [Double],
        random: inout SeededRandom
    ) -> [Float] {
        var sound = quietRoom(seconds: seconds, random: &random)
        var position = rate
        while true {
            let voice = voices[Int(random.next() >> 33) % voices.count]
            guard position + voice.count < sound.count else { return sound }
            for index in voice.indices { sound[position + index] += voice[index] * 0.5 }
            let pause = Double.random(in: gap[0]...gap[1], using: &random)
            position += voice.count + Int(pause * Double(rate))
        }
    }

    private static func typing(seconds: Int, random: inout SeededRandom) -> [Float] {
        var sound = quietRoom(seconds: seconds, random: &random)
        var position = rate
        while position + 400 < sound.count {
            let level = Float.random(in: 0.02...0.12, using: &random)
            for index in 0..<320 {
                sound[position + index] +=
                    Float.random(in: -0.5...0.5, using: &random) * level * exp(-Float(index) / 60)
            }
            let pause = Int(random.next() >> 33) % 16 == 0 ? 1.0...6.0 : 0.08...0.26
            position += Int(Double.random(in: pause, using: &random) * Double(rate))
        }
        return sound
    }
}
