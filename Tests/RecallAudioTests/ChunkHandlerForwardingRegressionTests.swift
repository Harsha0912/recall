import Foundation
import RecallCore
import RecallStorage
import Testing
import os

@testable import RecallAudio

private let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

struct ChunkHandlerForwardingRegressionTests {
    @Test func aPauseReachesTheClipsTheRealHandlerHolds() async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let clips = try (0..<3).map { index in
            try insertAudioSegment(
                context.database,
                stream: .mic,
                startedAt: base + Double(index)
            )
        }
        let real = TranscribingChunkHandler(context: context)
        let handler: any AudioChunkHandler = real

        #expect(handler.takeWaiting([clips[0]]) == [clips[0]])
        #expect(handler.takeAllButKept([clips[1]]) == [clips[1]])
        #expect(handler.takeWaiting([clips[1]]).isEmpty)
        let dropped = await handler.discardWaiting(PausedSpeech(pausedAt: base + 10))
        #expect(dropped == [clips[2]])
        await real.pipeline.waitUntilIdle()
    }

    @Test func aDeleteReachesTheWordsTheRealHandlerRemembers() async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let real = TranscribingChunkHandler(context: context)
        let handler: any AudioChunkHandler = real
        #expect(real.pipeline.heardWords.deletes(of: .mic) == 0)
        await handler.discardBuffered()
        #expect(real.pipeline.heardWords.deletes(of: .mic) == 1)
    }

    @Test func theRealHandlerKnowsWhenRecallRecords() async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let real = TranscribingChunkHandler(context: context)
        let handler: any AudioChunkHandler = real
        let worker = try #require(real.pipeline.heardWords.worker(for: .mic))
        let retry = await worker.modelRetry
        let tries = OSAllocatedUnfairLock(initialState: 0)
        retry.onReady { tries.withLock { $0 += 1 } }

        handler.retryModel(whileRecording: true)
        retry.modelUnavailable()
        retry.modelLoaded()
        #expect(tries.withLock { $0 } == 1)
        handler.retryModel(whileRecording: false)
    }
}
