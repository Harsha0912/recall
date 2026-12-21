import Foundation
import RecallAudio
import RecallCore

struct MeetingLabScript {
    static let seconds = 0.3
    static let frames = 4_800
    static let length = 8

    struct Line {
        let tick: Int
        let route: AudioStream
        let tone: Int
        let text: String
        let hasTurn: Bool

        init(_ tick: Int, _ route: AudioStream, _ tone: Int, _ text: String, turn: Bool = true) {
            self.tick = tick
            self.route = route
            self.tone = tone
            self.text = text
            self.hasTurn = turn
        }
    }

    let name: String
    let seed: Int
    let ticks: Int
    let lines: [Line]
    var invite = "Linden"
    var interruption = 0..<0
    var delay: Int?

    static var all: [Self] {
        let mixed: [Line] = [
            Line(4, .mic, 9, "Linden sent a note."),
            Line(11, .system, 2, "My name is Piper."),
            Line(19, .mic, 9, "I will call the customer."),
            Line(24, .system, 6, "I will call the customer instead."),
            Line(29, .system, 2, "Let us wait for a decision."),
            Line(40, .mic, 9, "No owner is confirmed.", turn: false),
            Line(53, .mic, 4, "Who should call?"),
            Line(58, .system, 6, "Piper, please wait."),
            Line(78, .system, 6, "The desk is quiet.", turn: false),
            Line(80, .mic, 4, "No one is assigned."),
            Line(96, .mic, 9, "We decided to wait."),
            Line(104, .system, 2, "We need a new date."),
        ]
        let room = mixed.map { Line($0.tick, .mic, $0.tone, $0.text, turn: $0.hasTurn) }
        var batches = [Line]()
        for batch in 0..<55 {
            let start = batch * 40
            batches.append(Line(start + 4, .mic, 8, "Open batch \(batch)."))
            batches.append(Line(start + 10, .system, 1, "Checking batch \(batch)."))
            batches.append(Line(start + 21, .mic, 8, "Please confirm the size."))
            batches.append(Line(start + 26, .system, 7, "Batch \(batch) is ready."))
        }
        return [
            Self(
                name: "pair",
                seed: 17,
                ticks: 80,
                lines: [
                    Line(4, .mic, 5, "We decided to ship Monday."),
                    Line(11, .system, 3, "My name is Piper."),
                    Line(27, .mic, 5, "Piper, is the carton ready?"),
                    Line(35, .system, 3, "I will check the blue carton."),
                    Line(51, .mic, 5, "Please confirm the size."),
                    Line(66, .system, 3, "We agreed on the large size."),
                ],
                delay: 66
            ),
            Self(name: "mixed", seed: 31, ticks: 120, lines: mixed, interruption: 37..<54),
            Self(name: "room", seed: 31, ticks: 120, lines: room),
            Self(name: "long", seed: 47, ticks: 2_200, lines: batches),
            Self(
                name: "held",
                seed: 73,
                ticks: 100,
                lines: [
                    Line(5, .system, 8, "My name is Rowan."),
                    Line(10, .mic, 3, "Mira has the sample.", turn: false),
                    Line(20, .mic, 7, "I will measure the coil."),
                    Line(26, .system, 1, "Rowan, was a date set?"),
                    Line(39, .mic, 3, "The gate is open."),
                    Line(51, .system, 8, "We agreed on a trial."),
                    Line(64, .system, 1, "The gate is open.", turn: false),
                    Line(82, .mic, 7, "I will file the result."),
                ],
                invite: "Mira"
            ),
        ]
    }

    func feed(_ stream: AudioStream, from start: Date, save: (AudioChunk) throws -> Void) throws {
        var chunker = AudioChunker(stream: stream)
        var tones = [Int: [Float]]()
        let track = lines.filter { $0.route == stream }
        for line in track where tones[line.tone] == nil {
            let pitch = Double(170 + seed + 47 * line.tone)
            tones[line.tone] = (0..<Self.frames).map {
                0.18 * Float(sin(2 * .pi * pitch * Double($0) / 16_000))
            }
        }
        let silent = [Float](repeating: 0, count: Self.frames)
        for tick in 0..<ticks {
            if stream == .system && interruption.contains(tick) { continue }
            var samples = silent
            for line in track where (line.tick..<line.tick + Self.length).contains(tick) {
                if let tone = tones[line.tone] {
                    for i in samples.indices { samples[i] += tone[i] }
                }
            }
            let at = start.addingTimeInterval(Self.seconds * Double(tick))
            for chunk in chunker.append(samples, startingAt: at) { try save(chunk) }
        }
        if let final = chunker.finish() { try save(final) }
    }
}

struct MeetingLabInjection: TranscriptionEngine, Diarizer {
    let tier = HardwareTier.light
    var words = [[TimedWord]]()
    var turns = [SpeakerTurn]()

    init(script: MeetingLabScript, stream: AudioStream, offset: Double, duration: Double) {
        for line in script.lines where line.route == stream {
            let start = Double(line.tick) * MeetingLabScript.seconds - offset
            let length = Double(MeetingLabScript.length) * MeetingLabScript.seconds
            guard start >= -0.001, start + length <= duration + 0.001 else { continue }
            let parts = line.text.split(separator: " ")
            let step = length / Double(parts.count)
            words.append(
                parts.enumerated().map { index, word in
                    TimedWord(
                        text: String(word),
                        start: start + Double(index) * step,
                        end: start + Double(index + 1) * step
                    )
                }
            )
            if line.hasTurn {
                turns.append(
                    SpeakerTurn(start: start, end: start + length, speakerID: "v\(line.tone)")
                )
            }
        }
    }

    func prepare() async throws {}

    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        guard AudioLevel.hasSound(samples) else { return [] }
        return words.flatMap { TranscriptSegmentBuilder.segments(from: $0) }
    }

    func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] { turns }
}
