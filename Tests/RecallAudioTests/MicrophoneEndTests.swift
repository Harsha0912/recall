import Foundation
import RecallCore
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
        let talking = Desk()
        talking.writtenAt = 2
        #expect(await talking.settles())
        #expect(talking.second == MicrophoneEnd.longestClip)
    }

    @Test func itNeverClaimsAnEndThatWasNotWritten() async {
        let stuck = Desk()
        stuck.closesAt = 1
        #expect(await !stuck.settles())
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
        mic.push(TestAudio.syllables(seconds: 31), startingAt: start)
        if fails {
            #expect(
                await eventually { await recorder.statusLine().contains("last save failed") }
            )
        } else {
            #expect(await eventually { (try? Self.clips(in: writer).isEmpty) == false })
        }
        var second = 0.0
        let settled = await recorder.writesMicrophone(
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

    private static func clips(in database: RecallDatabase) throws -> [AudioSegment] {
        try database.audioSegments.segments(from: .distantPast, to: .distantFuture)
    }

    @Test func onlyMicrophoneClipsNearTheEndMustBeWritten() throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let database = context.database
        let start = Date(timeIntervalSince1970: 10_000)
        let end = start.addingTimeInterval(100)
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
        func isWritten() throws -> Bool { try MicrophoneEnd.isWritten(in: database, until: end) }
        #expect(try isWritten())
        _ = try clip(.mic, 10, 20)
        _ = try clip(.system, 95, 99)
        #expect(try isWritten())
        let last = try clip(.mic, 90, 99)
        #expect(try !isWritten())
        try database.transcripts.insert(
            TranscriptRecord(
                audioSegmentID: last.id,
                stream: .mic,
                startedAt: last.startedAt,
                endedAt: last.endedAt,
                text: "Goodbye."
            )
        )
        #expect(try isWritten())
    }
}
