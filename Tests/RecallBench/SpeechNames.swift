import Foundation
import Metal
import RecallAudio

struct NamesSetup: Codable {
    let voices: [String]
    let sentences: [String]
    let seeds: [UInt64]
    let noise: [Double]
}

private struct Talk {
    struct Line {
        let samples: Range<Int>
        let speaker: Int
    }

    let samples: [Float]
    let lines: [Line]

    init(seed: UInt64, seconds: Int, people: Int, noise: Double, voices: [[[Float]]]) {
        let rate = AudioChunk.transcriptionSampleRate
        var random = SeededRandom(state: seed)
        var sound = (0..<(seconds * rate)).map { _ in
            Float(Double.random(in: -noise...noise, using: &random))
        }
        let cast = voices.indices.shuffled(using: &random).prefix(people)
        let loudness = cast.map { _ in Float.random(in: 0.2...0.6, using: &random) }
        var spoken: [Line] = []
        var time = 1.0
        var person = 0
        speaking: while true {
            for _ in 0..<Int.random(in: 1...3, using: &random) {
                let clips = voices[cast[person]]
                let clip = clips[Int.random(in: clips.indices, using: &random)]
                let start = Int(time * Double(rate))
                if start + clip.count + rate > sound.count { break speaking }
                for index in clip.indices { sound[start + index] += clip[index] * loudness[person] }
                spoken.append(Line(samples: start..<(start + clip.count), speaker: person))
                time += Double(clip.count) / Double(rate)
                time += Double.random(in: 0.15...0.7, using: &random)
            }
            if people > 1 {
                person = (person + Int.random(in: 1..<people, using: &random)) % people
            }
            time += Double.random(in: 0.2...1.2, using: &random)
        }
        samples = sound
        lines = spoken
    }

    func named(by turns: [SpeakerTurn]) -> [String?] {
        let rate = Double(AudioChunk.transcriptionSampleRate)
        return lines.map { line in
            var heard: [String: Double] = [:]
            for turn in turns {
                let start = max(turn.start, Double(line.samples.lowerBound) / rate)
                let end = min(turn.end, Double(line.samples.upperBound) / rate)
                if end > start { heard[turn.speakerID, default: 0] += end - start }
            }
            return heard.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        }
    }

    func right(_ names: [String?]) -> Int {
        var counts: [Int: [String: Int]] = [:]
        for (name, line) in zip(names, lines) {
            if let name { counts[line.speaker, default: [:]][name, default: 0] += 1 }
        }
        let people = counts.keys.sorted()
        func best(_ place: Int, without used: Set<String>) -> Int {
            guard place < people.count else { return 0 }
            var most = best(place + 1, without: used)
            for (name, count) in counts[people[place]] ?? [:] where !used.contains(name) {
                most = max(most, count + best(place + 1, without: used.union([name])))
            }
            return most
        }
        return best(0, without: [])
    }
}

enum SpeechNames {
    private static let lengths = [40, 90, 180, 300, 600]
    private static let people = [2, 3, 1, 4, 2, 3]

    static func run(_ part: String, work: URL) async throws {
        print("INFO graphics \(MTLCreateSystemDefaultDevice()?.name ?? "none")")
        switch part {
        case "speech-fetch": try await fetch()
        case "speech-names": try await names(work)
        case "speech-loads": try await loads(work)
        default: throw CocoaError(.featureUnsupported)
        }
        print("DONE \(part)")
    }

    private static func fetch() async throws {
        try await SpeechModels.liveDiarizer().prepare()
        try await SpeechModels.offlineDiarizer().prepare()
    }

    private static func read(_ work: URL) throws -> (NamesSetup, [[[Float]]]) {
        let data = try Data(contentsOf: work.appendingPathComponent("names.json"))
        let setup = try JSONDecoder().decode(NamesSetup.self, from: data)
        guard setup.voices.count >= 6, setup.sentences.count >= 8, !setup.noise.isEmpty,
            Set(setup.seeds).count == setup.seeds.count
        else { throw SpeechSetup.Invalid(description: "names.json isn't complete") }
        let voices = try setup.voices.indices.map { voice in
            try setup.sentences.indices.map { sentence in
                let file = work.appendingPathComponent("names/\(voice)-\(sentence).wav")
                let samples = try AudioFileReader.samples(from: file)
                guard let start = samples.firstIndex(where: { abs($0) > 1e-3 }),
                    let end = samples.lastIndex(where: { abs($0) > 1e-3 })
                else { throw SpeechSetup.Invalid(description: "an empty voice file") }
                return Array(samples[start...end])
            }
        }
        return (setup, voices)
    }

    private static func names(_ work: URL) async throws {
        try SpeechFolder.useModels(["speaker-diarization"], from: work)
        let (setup, voices) = try read(work)
        for (index, seed) in setup.seeds.enumerated() {
            let seconds = lengths[index % lengths.count]
            let count = people[index % people.count]
            let talk = Talk(
                seed: seed,
                seconds: seconds,
                people: count,
                noise: setup.noise[index % setup.noise.count],
                voices: voices
            )
            let turns = try? await SpeechModels.offlineDiarizer()
                .speakerTurns(samples: talk.samples)
            let named = talk.named(by: turns ?? [])
            let found = named.compactMap { $0 }.count
            let right = talk.right(named)
            print("NAMED \(index) " + named.map { $0 ?? "-" }.joined(separator: ","))
            print(
                "TALK \(index) seconds \(seconds) people \(count) lines \(talk.lines.count)",
                "right \(right) wrong \(found - right) missing \(named.count - found)",
                "voices \(Set(named.compactMap { $0 }).count) failed \(turns == nil ? 1 : 0)"
            )
        }
    }

    private static func loads(_ work: URL) async throws {
        try SpeechFolder.useModels(["speaker-diarization"], from: work)
        let (setup, voices) = try read(work)
        let remark = Talk(seed: setup.seeds[0], seconds: 7, people: 1, noise: 0.001, voices: voices)
        let long = Talk(
            seed: setup.seeds[0] &+ 5,
            seconds: 600,
            people: 3,
            noise: 0.001,
            voices: voices
        )
        let before = SpeechFolder.memory().highest
        print("METRIC before_mb \(before)")
        for (name, talk) in [("remark", remark), ("remark", remark), ("long", long)] {
            let written = SpeechFolder.memory().written
            let cpu = Clock.processCPU()
            let wall = Clock.wall()
            let diarizer = SpeechModels.offlineDiarizer()
            try await diarizer.prepare()
            let loaded = SpeechFolder.memory().written
            let ready = Clock.wall()
            let turns = try await diarizer.speakerTurns(samples: talk.samples)
            print(
                "LOAD \(name) written_load \(loaded - written)",
                "written_pass \(SpeechFolder.memory().written - loaded)",
                "load_ms \((ready - wall) * 1_000) pass_ms \((Clock.wall() - ready) * 1_000)",
                "cpu_ms \((Clock.processCPU() - cpu) * 1_000)",
                "highest_mb \(SpeechFolder.memory().highest)",
                "neural_mb \(SpeechFolder.peaks().neural) turns \(turns.count)"
            )
        }
    }
}
