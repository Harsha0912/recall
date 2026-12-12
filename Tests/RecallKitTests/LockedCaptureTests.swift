import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@Test func aScreenTextTickThatRacesTheLockSavesNothing() async throws {
    let (pipeline, store) = try makePipeline([makeSnapshot("first")])
    let gate = AwayGate()
    let source = ScreenTextSource(
        pipeline: pipeline,
        interval: 60,
        isTrusted: { true },
        isAway: { gate.isAway }
    )
    await source.apply(RecordingState())

    gate.set(.screenLocked, active: true)
    let report = await source.tick()

    guard case .paused = report else {
        Issue.record("expected paused, got \(report)")
        return
    }
    #expect(try store.count() == 0)
}

@Test func aScreenTextTickWhileTheDisplaySleepsSavesNothing() async throws {
    let (pipeline, store) = try makePipeline([makeSnapshot("first")])
    let gate = AwayGate()
    let source = ScreenTextSource(
        pipeline: pipeline,
        interval: 60,
        isTrusted: { true },
        isAway: { gate.isAway }
    )
    gate.set(.displayAsleep, active: true)
    await source.apply(gate.adjusted(RecordingState()))

    let report = await source.tick()

    guard case .paused = report else {
        Issue.record("expected paused, got \(report)")
        return
    }
    #expect(try store.count() == 0)
}

@Test func rowsInsideALockedIntervalAreCounted() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-rows-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let locked = Date(timeIntervalSince1970: 1_800_000_000)
    let unlocked = locked.addingTimeInterval(600)
    for seconds in [-30.0, 60, 700] {
        try database.moments.insert(
            Moment(
                timestamp: locked.addingTimeInterval(seconds),
                appName: "Notes",
                bundleID: "com.example.notes",
                windowTitle: "Made up",
                text: "made up text \(seconds)",
                source: .accessibility
            )
        )
    }
    let before = AudioSegment(
        stream: .mic,
        file: "media/a.m4a.enc",
        startedAt: locked.addingTimeInterval(-20),
        endedAt: locked.addingTimeInterval(2),
        bytes: 10
    )
    let ranOn = AudioSegment(
        stream: .mic,
        file: "media/b.m4a.enc",
        startedAt: locked.addingTimeInterval(-20),
        endedAt: locked.addingTimeInterval(40),
        bytes: 10
    )
    _ = try database.audioSegments.insert(before)
    _ = try database.audioSegments.insert(ranOn)

    let rows = try RowsInRange.count(in: database, from: locked, to: unlocked)

    #expect(rows == RowsInRange(moments: 1, frames: 0, audioSegments: 1))
    #expect(rows.line == "moments 1, frames 0, audio clips 1")
}
