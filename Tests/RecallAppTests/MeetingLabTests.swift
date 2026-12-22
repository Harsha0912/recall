import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallApp
@testable import RecallAudio

struct MeetingLabTests {
    @Test func generatedMeetings() async throws {
        var observations = Data()
        for script in MeetingLabScript.all {
            let fixture = try PanelSearchFixture()
            defer {
                fixture.clean()
                #expect(!FileManager.default.fileExists(atPath: fixture.context.dataDirectory.path))
            }
            observations.append(try await run(script, in: fixture))
            observations.append(10)
        }
        let report = try await grade(observations)
        print("MEETING_LAB_RESULT " + report)
    }

    private func grade(_ observations: Data) async throws -> String {
        try await offTheTestThreads {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.currentDirectoryURL = ScriptSandbox.repoRoot
            process.environment = ["PATH": "/usr/bin:/bin", "HOME": "/var/empty"]
            process.arguments = ["-IB", "scripts/meeting_lab_controls.py"]
            let input = Pipe()
            let output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            try process.run()
            try input.fileHandleForWriting.write(contentsOf: observations)
            try input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0 && !data.isEmpty)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }
    }

    private func run(_ script: MeetingLabScript, in fixture: PanelSearchFixture) async throws
        -> Data
    {
        let began = DispatchTime.now().uptimeNanoseconds
        let context = fixture.context
        let start = fixture.start
        let range = try #require(
            MeetingNotesRange(
                start: start,
                end: start.addingTimeInterval(Double(script.ticks) * MeetingLabScript.seconds)
            )
        )
        let saver = AudioSegmentSaver(
            database: context.database,
            mediaFiles: context.mediaFiles,
            workFolder: context.dataDirectory
        )
        let reader = EncryptedAudioReader(mediaFiles: context.mediaFiles)
        let transcripts = TranscriptSaver(database: context.database)
        var audio = [String: [Int]]()
        var gaps = [[Int]]()
        var playback = [[Int]]()
        var pending: (AudioSegment, [TranscriptRecord])?

        func ms(_ date: Date) -> Int {
            Int((date.timeIntervalSince(start) * 1_000).rounded())
        }

        func submit(_ segment: AudioSegment, _ rows: [TranscriptRecord]) throws {
            for _ in 0..<2 {
                try transcripts.save(
                    rows,
                    stream: segment.stream,
                    audioSegment: segment,
                    startedAt: segment.startedAt,
                    endedAt: segment.endedAt
                )
            }
        }

        for stream in AudioStream.allCases {
            var labels = SpeakerLabels(stream: stream)
            var previous: TranscriptRedactor.Spoken?
            var segments = [AudioSegment]()
            var cells = [Int]()
            var chunker = AudioChunker(stream: stream)
            var next = start
            try script.feed(stream, from: start) { samples, time in
                if stream == .system && ms(next) < ms(time) {
                    gaps.append([ms(next), ms(time)])
                }
                let duration = Double(samples.count) / Double(AudioChunk.transcriptionSampleRate)
                next = time.addingTimeInterval(duration)
                for chunk in chunker.append(samples, startingAt: time) {
                    segments.append(try saver.save(chunk))
                }
            }
            if let chunk = chunker.finish() { segments.append(try saver.save(chunk)) }
            for segment in segments {
                if segment.stream == .system {
                    playback.append([ms(segment.startedAt), ms(segment.endedAt)])
                }
                let offset = segment.startedAt.timeIntervalSince(start)
                let duration = segment.endedAt.timeIntervalSince(segment.startedAt)
                let samples = try reader.samples(of: segment)
                cells += activeCells(samples, offset: offset, duration: duration)
                let injection = MeetingLabInjection(
                    script: script,
                    stream: stream,
                    offset: offset,
                    duration: duration
                )
                let transcriber = ChunkTranscriber(engine: injection, diarizer: injection)
                let heard = try await transcriber.listen(to: samples)
                let records = transcriber.records(
                    from: heard,
                    stream: stream,
                    startedAt: segment.startedAt,
                    audioEnd: segment.endedAt,
                    audioSegmentID: segment.id,
                    labels: &labels,
                    previous: &previous
                )
                if stream == .system, let delay = script.delay,
                    offset <= Double(delay) * MeetingLabScript.seconds,
                    Double(delay) * MeetingLabScript.seconds < offset + duration
                {
                    pending = (segment, records)
                } else {
                    try submit(segment, records)
                }
            }
            audio[stream.rawValue] = cells
        }

        let before = try await MeetingNotesPreview.load(context: context, range: range, app: .teams)
        if let pending { try submit(pending.0, pending.1) }
        let preview = try await MeetingNotesPreview.load(
            context: context,
            range: range,
            app: .teams
        )
        var draft = MeetingNotesDraft()
        draft.accept(MeetingInvite(title: nil, invited: [script.invite]))
        draft.notes = MeetingHighlights.draft(lines: preview.lines, partial: preview.partial)
        let exported = draft.export
        let elapsed = (DispatchTime.now().uptimeNanoseconds - began) / 1_000
        let local = try await MeetingNotesPreview.load(context: context, range: range, app: .zoom)
        let saved = try context.database.transcripts.segments(
            from: range.start,
            to: range.end,
            withTextOnly: true
        )

        func lines(_ source: MeetingNotesPreview) -> [[Any]] {
            source.lines.map { line in
                let route = ["Microphone": "mic", "System audio": "system"][line.stream]
                return [route ?? "", ms(line.time), line.quote]
            }
        }

        let rows: [[Any]] = zip(saved, SpeakerIntroductions.named(saved)).map { record, display in
            [
                record.stream.rawValue, ms(record.startedAt), ms(record.endedAt),
                record.text, record.speaker ?? "", display.speaker ?? "",
            ]
        }
        return try JSONSerialization.data(withJSONObject: [
            "name": script.name, "seed": script.seed, "ticks": script.ticks,
            "audio": audio, "gaps": gaps, "playback": playback,
            "records": rows, "before": lines(before),
            "preview": lines(preview), "local": lines(local), "draft": exported,
            "elapsedUS": elapsed,
            "clocks": (0..<script.ticks).map {
                MeetingNotesRange.clock(
                    start.addingTimeInterval(Double($0) * MeetingLabScript.seconds)
                )
            },
        ])
    }

    private func activeCells(_ samples: [Float], offset: Double, duration: Double) -> [Int] {
        let rate = AudioChunk.transcriptionSampleRate
        let frames = MeetingLabScript.frames
        let first = Int((offset * Double(rate)).rounded())
        let end = first + min(samples.count, Int((duration * Double(rate)).rounded()))
        var cells = [Int]()
        for tick in (first / frames)...(end / frames) {
            let center = tick * frames + frames / 2
            let window = (center - 800)..<(center + 800)
            if window.lowerBound >= first, window.upperBound <= end,
                AudioLevel.hasSound(
                    Array(samples[(window.lowerBound - first)..<(window.upperBound - first)])
                )
            {
                cells.append(tick)
            }
        }
        return cells
    }
}
