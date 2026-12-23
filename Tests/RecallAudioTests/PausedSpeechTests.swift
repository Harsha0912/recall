import Foundation
import RecallStorage
import Testing
import os

@testable import RecallAudio

@Test(arguments: [
    (-90.0, -61.0, false), (-90, -60, false), (-90, -59.9, true), (-60, -30, true),
    (-5, 2, true), (0, 5, false), (3, 8, false),
])
func pausedSpeechCoversTheMinuteBeforeThePause(example: (Double, Double, Bool)) {
    let pausedAt = Date(timeIntervalSince1970: 1_000)
    let clip = AudioSegment(
        stream: .mic,
        file: "clip",
        startedAt: pausedAt + example.0,
        endedAt: pausedAt + example.1,
        bytes: 1
    )
    #expect(PausedSpeech(pausedAt: pausedAt).includes(clip) == example.2)
}

@Test func anOlderPartShorterThanASecondIsNotKept() throws {
    let context = try makeTestContext()
    defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
    let saver = AudioSegmentSaver(
        database: context.database,
        mediaFiles: context.mediaFiles,
        workFolder: context.dataDirectory
    )
    let start = Date() - 100
    let clip = try saver.save(
        AudioChunk(stream: .mic, startedAt: start, samples: TestAudio.tone(seconds: 5, level: 0.3))
    )
    #expect(saver.part(of: clip, before: start + 0.9) == nil)
    #expect(saver.part(of: clip, before: start - 3) == nil)
    let part = try #require(saver.part(of: clip, before: start + 2))
    #expect(part.startedAt == clip.startedAt)
    #expect(part.endedAt <= start + 2 && part.endedAt > start + 1.99)
}

enum ChangeBeforeTheSwap: CaseIterable, Sendable { case nothing, deleted, heard }

@Test(arguments: ChangeBeforeTheSwap.allCases)
func theOlderPartIsKeptOnlyIfItsClipStillWaits(change: ChangeBeforeTheSwap) throws {
    let context = try makeTestContext()
    defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
    let saver = AudioSegmentSaver(
        database: context.database,
        mediaFiles: context.mediaFiles,
        workFolder: context.dataDirectory
    )
    let start = Date() - 100
    let clip = try saver.save(
        AudioChunk(stream: .mic, startedAt: start, samples: TestAudio.tone(seconds: 5, level: 0.3))
    )
    let part = try #require(saver.part(of: clip, before: start + 2))
    let identity = try #require(clip.identity)
    switch change {
    case .nothing: break
    case .deleted:
        _ = try context.database.audioSegments.delete(id: identity.id, matchingFile: clip.file)
    case .heard:
        try context.database.transcripts.insert(
            TranscriptRecord(
                audioSegmentID: identity.id,
                stream: .mic,
                startedAt: clip.startedAt,
                endedAt: clip.endedAt,
                text: "words"
            )
        )
    }
    var lost: [ClosedRange<Date>] = []
    let kept = saver.delete(segments: [identity], keeping: [identity: part]) { lost.append($0) }
    #expect(lost.count == (change == .deleted ? 0 : 1))
    let lostFrom = change == .nothing ? part.endedAt : clip.startedAt
    #expect(lost.allSatisfy { abs($0.lowerBound.timeIntervalSince(lostFrom)) < 0.01 })
    #expect(lost.allSatisfy { abs($0.upperBound.timeIntervalSince(clip.endedAt)) < 0.01 })
    let saved = try context.database.audioSegments.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.map(\.file) == kept.compactMap(\.audioSegment?.file))
    #expect(kept.isEmpty == (change != .nothing))
    #expect(try context.database.transcripts.count() == (change == .heard ? 1 : 0))
    let media = context.dataDirectory.appendingPathComponent("media")
    let files = (FileManager.default.enumerator(atPath: media.path)?.compactMap { $0 as? String })?
        .filter { $0.hasSuffix(".m4a.enc") }
    #expect(files?.count == saved.count)
}

@Test func onlyAClockJumpMakesRecentClipsCountWhateverTheirTime() {
    let jump = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)
    let recent = RecentClips(wallClock: { Date() + jump.withLock { $0 } })
    let clip = AudioSegment(
        stream: .mic,
        file: "clip",
        startedAt: Date() - 500,
        endedAt: Date() - 490,
        bytes: 1
    )
    recent.add(clip)
    #expect(!recent.pausedSpeech().includes(clip))
    jump.withLock { $0 = 600 }
    let speech = recent.pausedSpeech()
    #expect(speech.includes(clip))
    #expect(!speech.crosses(clip))
    #expect(recent.pausedSpeech().includes(clip))
}

@Test(arguments: [(20.0, true), (28_800, false)])
func sleepIsNotAClockJump(slept: Double, isRecent: Bool) {
    let start = Date()
    let began = ContinuousClock.now
    let passed = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)
    let recent = RecentClips(
        wallClock: { start + passed.withLock { $0 } },
        steadyClock: { began + .seconds(passed.withLock { $0 }) }
    )
    let clip = AudioSegment(
        stream: .mic,
        file: "clip",
        startedAt: start - 5,
        endedAt: start - 1,
        bytes: 1
    )
    recent.add(clip)
    passed.withLock { $0 = slept }
    let speech = recent.pausedSpeech()
    #expect(speech.includes(clip) == isRecent)
    #expect(speech.misdated.isEmpty)
}

@Test func clipsStampedAfterThePauseCountLongAfterTheClockWasSetBack() {
    let start = Date()
    let began = ContinuousClock.now
    let passed = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)
    let jump = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)
    let recent = RecentClips(
        wallClock: {
            let ahead: TimeInterval = passed.withLock { $0 } + jump.withLock { $0 }
            return start + ahead
        },
        steadyClock: { began + .seconds(passed.withLock { $0 }) }
    )
    func clip(_ file: String, endedAt end: TimeInterval) -> AudioSegment {
        AudioSegment(
            stream: .mic,
            file: file,
            startedAt: start + end - 10,
            endedAt: start + end,
            bytes: 1
        )
    }
    jump.withLock { $0 = -20 }
    recent.add(clip("first", endedAt: -1))
    for second in [100.0, 200, 300] {
        passed.withLock { $0 = second }
        recent.add(clip("clip \(second)", endedAt: second - 1))
    }
    passed.withLock { $0 = 305 }
    let speech = recent.pausedSpeech()
    let last = clip("clip 300.0", endedAt: 299)
    #expect(speech.includes(last))
    #expect(!speech.crosses(last))
    #expect(!speech.includes(clip("clip 100.0", endedAt: 99)))
}

@Test func aClipIsTakenOnlyWhileItWaits() {
    func clip(_ id: Int64) -> AudioSegment {
        AudioSegment(
            id: id,
            stream: .mic,
            file: "clip \(id)",
            startedAt: Date(timeIntervalSince1970: 0),
            endedAt: Date(timeIntervalSince1970: 5),
            bytes: 1
        )
    }
    let claims = ClipClaims()
    let clips = (1...4).map { clip(Int64($0)) }
    let ids = clips.compactMap(\.identity)
    #expect(claims.use(ids[0]))
    #expect(claims.use(ids[1]))
    claims.release(ids[1])
    #expect(claims.use(ids[2]))
    claims.gotWords(ids[2])
    #expect(claims.take(clips) == [clips[1], clips[3]])
    #expect(!claims.use(ids[1]) && !claims.use(ids[3]))
    #expect(claims.isTaken(ids[1]) && !claims.isTaken(ids[0]))
    #expect(claims.take(clips).isEmpty)
    #expect(claims.take(files: ["clip 1", "clip 3", "clip 5"]) == ["clip 5"])
    let late = clip(5)
    #expect(late.identity.map(claims.use) == false)
    #expect(claims.takeAllButKept([clips[0], clips[2], late]) == [late])
    #expect(claims.take([late]).isEmpty)
    claims.release(ids[0])
    #expect(claims.take(clips) == [clips[0]])
}
