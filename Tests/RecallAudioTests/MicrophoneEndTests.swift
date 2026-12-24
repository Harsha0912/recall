import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing

@testable import RecallAudio
@testable import RecallStorage

struct MicrophoneEndTests {
    private final class Desk: @unchecked Sendable {
        var second = 0.0
        var closesAt = Double.infinity
        var failsAt = Double.infinity
        var writtenAt = Double.infinity
        let end = Date(timeIntervalSince1970: 10_000)

        func settles(cancelAt: Double = .infinity) async -> Bool {
            await MicrophoneEnd.settles(
                after: end,
                clip: {
                    if self.second >= self.failsAt { return .failed }
                    return self.second >= self.closesAt ? .closed : .open
                },
                written: { self.second >= self.writtenAt },
                now: { self.end.addingTimeInterval(self.second) },
                tick: {
                    self.second += 1
                    if self.second >= cancelAt { throw CancellationError() }
                }
            )
        }
    }

    @Test func itWaitsForTheOpenClipAndItsWords() async {
        let desk = Desk()
        desk.closesAt = 4
        desk.writtenAt = 9
        #expect(await desk.settles())
        #expect(desk.second == 9)
        let checking = Desk()
        checking.closesAt = 4
        checking.writtenAt = 0
        #expect(await checking.settles())
        #expect(checking.second == 6)
        let slow = Desk()
        slow.closesAt = 90
        slow.writtenAt = 0
        #expect(await slow.settles())
        #expect(slow.second == 92)
    }

    @Test func itNeverClaimsAnEndThatWasNotWritten() async {
        let stuck = Desk()
        stuck.closesAt = 1
        #expect(await !stuck.settles())
        let open = Desk()
        open.writtenAt = 0
        #expect(await !open.settles())
        let stopped = Desk()
        stopped.closesAt = 1
        stopped.writtenAt = 9
        #expect(await !stopped.settles(cancelAt: 5))
        for failsAt in [2.0, 39] {
            let failed = Desk()
            failed.writtenAt = 0
            failed.failsAt = failsAt
            #expect(await !failed.settles())
            #expect(failed.second == failsAt)
        }
    }

    @Test(arguments: [true, false])
    func aRealRecordersFailedSaveKeepsTheWarning(fails: Bool) async throws {
        let base = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: base.dataDirectory) }
        let url = base.dataDirectory.appendingPathComponent("busy.db")
        let keys = InMemoryKeyStore()
        let database = try RecallDatabase(databaseURL: url, keyStore: keys)
        let writer = try RecallDatabase(databaseURL: url, keyStore: keys)
        database.database.setBusyTimeout(milliseconds: 0)
        let mic = FakeAudioInput()
        let recorder = AudioRecorder(
            context: CaptureContext(
                config: base.config,
                hardware: base.hardware,
                database: database,
                mediaFiles: base.mediaFiles
            ),
            chunkHandler: CollectingHandler(),
            inputs: [.mic: mic],
            options: AudioRecorderOptions(streams: [.mic]),
            timing: .fast,
            workFolder: base.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            busyRetry: BusyRetry(attempts: 2)
        )
        try await recorder.start()
        if fails { try writer.database.execute("BEGIN IMMEDIATE") }
        let start = Date() - 100
        let end = start.addingTimeInterval(31)
        mic.push(
            TestAudio.syllables(seconds: 31) + TestAudio.silence(seconds: 5),
            startingAt: start
        )
        if fails {
            try await waitUntil("the failed save in the status line") {
                await recorder.statusLine().contains("last save failed")
            }
        } else {
            try await waitUntil("two saved clips") { (try? Self.clips(in: writer).count) == 2 }
        }
        var second = 0.0
        let settled = await recorder.writesMicrophone(
            from: start,
            until: end,
            in: database,
            now: { end.addingTimeInterval(second) },
            tick: {
                second += 10
                guard !fails, second == 60 else { return }
                for clip in try Self.clips(in: writer) {
                    try writer.transcripts.insert(
                        TranscriptRecord(
                            audioSegmentID: clip.id,
                            stream: .mic,
                            startedAt: clip.startedAt,
                            endedAt: clip.endedAt,
                            text: "Goodbye."
                        )
                    )
                }
            }
        )
        #expect(settled == !fails)
        #expect(second == (fails ? 10 : 60))
        if fails { try writer.database.execute("COMMIT") }
        await recorder.stop()
    }

    @Test(.timeLimit(.minutes(5)))
    func aFailedSaveCountsEvenIfTheNextOneWorks() async throws {
        let base = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: base.dataDirectory) }
        let url = base.dataDirectory.appendingPathComponent("busy.db")
        let keys = InMemoryKeyStore()
        let database = try RecallDatabase(databaseURL: url, keyStore: keys)
        let writer = try RecallDatabase(databaseURL: url, keyStore: keys)
        database.database.setBusyTimeout(milliseconds: 0)
        let mic = FakeAudioInput()
        let recorder = AudioRecorder(
            context: CaptureContext(
                config: base.config,
                hardware: base.hardware,
                database: database,
                mediaFiles: base.mediaFiles
            ),
            chunkHandler: CollectingHandler(),
            inputs: [.mic: mic],
            options: AudioRecorderOptions(streams: [.mic]),
            timing: .fast,
            workFolder: base.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            busyRetry: BusyRetry(attempts: 2)
        )
        try await recorder.start()
        let start = Date() - 100
        let end = start.addingTimeInterval(80)
        let speech = TestAudio.syllables(seconds: 5) + TestAudio.silence(seconds: 5)
        var ticks = 0
        let settled = await recorder.writesMicrophone(
            from: start,
            until: end,
            in: database,
            now: { end.addingTimeInterval(Double(ticks)) },
            tick: {
                ticks += 1
                guard ticks == 1 else { return }
                try writer.database.execute("BEGIN IMMEDIATE")
                mic.push(speech, startingAt: start)
                await waitUntilOrRecord("the failed save in the status line") {
                    await recorder.statusLine().contains("last save failed")
                }
                try writer.database.execute("COMMIT")
                mic.push(speech, startingAt: start.addingTimeInterval(10))
                await waitUntilOrRecord("a save that works") {
                    await !recorder.statusLine().contains("last save failed")
                }
            }
        )
        #expect(!settled)
        #expect(ticks == 1)
        #expect(await recorder.failedMicrophoneSaves() == 1)
        await recorder.stop()
    }

    private actor HeldCheck: SpeechCheck {
        private var waiting: CheckedContinuation<Void, Never>?
        private var open = false
        var isWaiting: Bool { waiting != nil }

        func verdict(on samples: [Float]) async -> SpeechVerdict {
            if !open { await withCheckedContinuation { waiting = $0 } }
            return .speech
        }

        func release() {
            open = true
            waiting?.resume()
            waiting = nil
        }
    }

    @Test(.timeLimit(.minutes(5)), arguments: [false, true])
    func aClipStillBeingCheckedForSpeechKeepsTheWarning(discards: Bool) async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let mic = FakeAudioInput()
        let check = HeldCheck()
        let recorder = AudioRecorder(
            context: context,
            chunkHandler: CollectingHandler(),
            inputs: [.mic: mic],
            options: AudioRecorderOptions(streams: [.mic]),
            timing: .fast,
            workFolder: context.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            speechCheck: check
        )
        try await recorder.start()
        let start = Date() - 100
        let end = start.addingTimeInterval(31)
        mic.push(
            TestAudio.syllables(seconds: 29) + TestAudio.silence(seconds: 5),
            startingAt: start
        )
        try await waitUntil("the speech check to begin") { await check.isWaiting }
        #expect(await recorder.holdsMicrophoneClip(startedBy: end))
        #expect(await !recorder.holdsMicrophoneClip(startedBy: start - 1))
        if discards {
            await recorder.discardBuffered()
            #expect(await !recorder.holdsMicrophoneClip(startedBy: end))
            await check.release()
            await recorder.stop()
            return
        }
        var second = 0.0
        var releasedAt = 0.0
        let settled = await recorder.writesMicrophone(
            from: start,
            until: end,
            in: context.database,
            now: { end.addingTimeInterval(second) },
            tick: {
                second += 1
                guard second >= 60, releasedAt == 0 else { return }
                #expect(try Self.clips(in: context.database).isEmpty)
                releasedAt = second
                await check.release()
                await waitUntilOrRecord("a saved clip") {
                    (try? Self.clips(in: context.database).isEmpty) == false
                }
                for clip in try Self.clips(in: context.database) {
                    try context.database.transcripts.insert(
                        TranscriptRecord(
                            audioSegmentID: clip.id,
                            stream: .mic,
                            startedAt: clip.startedAt,
                            endedAt: clip.endedAt,
                            text: "Goodbye."
                        )
                    )
                }
            }
        )
        #expect(settled)
        #expect(releasedAt == 60)
        #expect(second >= 62)
        await recorder.stop()
    }

    private static func clips(in database: RecallDatabase) throws -> [AudioSegment] {
        try database.audioSegments.segments(from: .distantPast, to: .distantFuture)
    }

    @Test func everyMicrophoneClipInTheReviewMustBeWritten() throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let database = context.database
        let start = Date(timeIntervalSince1970: 10_000)
        let end = start.addingTimeInterval(100)
        func write(_ clip: AudioSegment) throws {
            try database.transcripts.insert(
                TranscriptRecord(
                    audioSegmentID: clip.id,
                    stream: .mic,
                    startedAt: clip.startedAt,
                    endedAt: clip.endedAt,
                    text: "Goodbye."
                )
            )
        }
        func clip(_ stream: AudioStream, _ from: Double, _ to: Double) throws -> AudioSegment {
            try database.audioSegments.insert(
                AudioSegment(
                    stream: stream,
                    file: UUID().uuidString,
                    startedAt: start.addingTimeInterval(from),
                    endedAt: start.addingTimeInterval(to),
                    bytes: 1
                )
            )
        }
        func isWritten() throws -> Bool {
            try MicrophoneEnd.isWritten(in: database, from: start, until: end)
        }
        #expect(try isWritten())
        _ = try clip(.mic, -30, -10)
        _ = try clip(.mic, 110, 120)
        _ = try clip(.system, 95, 99)
        #expect(try isWritten())
        let first = try clip(.mic, -5, 5)
        #expect(try !isWritten())
        try write(first)
        #expect(try isWritten())
        let beforeListening = try clip(.mic, 40, 55)
        let last = try clip(.mic, 90, 99)
        try write(last)
        #expect(try !isWritten())
        try write(beforeListening)
        #expect(try isWritten())
    }
}
