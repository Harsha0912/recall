import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallAudio

private final class StatusClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 9_000)

    var now: Date { lock.withLock { current } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

@Test func pendingClipCountIsCountedAtMostEveryThirtySeconds() async throws {
    let database = try makeTestDatabase()
    let clock = StatusClock()
    let source = TranscriptionStatusSource(
        work: { "0 chunks transcribed" },
        database: database,
        now: { clock.now }
    )
    _ = try insertAudioSegment(database, startedAt: Date(timeIntervalSince1970: 1_000))
    #expect(await source.statusLine() == "0 chunks transcribed, 1 clips pending")

    _ = try insertAudioSegment(database, startedAt: Date(timeIntervalSince1970: 1_100))
    clock.advance(29)
    #expect(await source.statusLine() == "0 chunks transcribed, 1 clips pending")

    clock.advance(1)
    #expect(await source.statusLine() == "0 chunks transcribed, 2 clips pending")
}
