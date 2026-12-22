import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallScreen

private let off = "OCR: off, the visual record is off"
private let note =
    "Window in front is too long to read in full, so some of its text may not be saved"

private func long(_ text: String, bundleID: String = "com.apple.Notes") -> ScreenSnapshot {
    var snapshot = makeSnapshot(text, bundleID: bundleID, title: "Quarterly plan")
    snapshot.isTooLong = true
    return snapshot
}

@Test func theStatusSaysWhenTheWindowInFrontIsTooLong() async throws {
    let (pipeline, _) = try makePipeline([
        long("One"), long("One"), makeSnapshot("Two"), long("Three"),
    ])
    let source = ScreenTextSource(pipeline: pipeline, interval: 60, isTrusted: { true })
    #expect(await source.statusDetails() == [off])

    await source.tick()
    #expect(await source.statusDetails() == [off, note])
    await source.tick()
    #expect(await source.statusDetails() == [off, note])
    await source.tick()
    #expect(await source.statusDetails() == [off])
    await source.tick()
    #expect(await source.statusDetails() == [off, note])
    await source.tick()
    #expect(await source.statusDetails() == [off])
}

@Test func theLongWindowNoteGoesAwayWhenRecordingPausesOrStops() async throws {
    let (pipeline, _) = try makePipeline([long("One"), long("Two")])
    let source = ScreenTextSource(pipeline: pipeline, interval: 60, isTrusted: { true })

    await source.tick()
    var state = RecordingState()
    state.paused = true
    await source.apply(state)
    #expect(await source.statusDetails() == [off])
    await source.tick()
    #expect(await source.statusDetails() == [off])

    state.paused = false
    await source.apply(state)
    await source.tick()
    #expect(await source.statusDetails().contains(note))
    await source.stop()
    #expect(await !source.statusDetails().contains(note))
}

@Test func anExcludedWindowIsNeverCalledTooLong() async throws {
    let (pipeline, _) = try makePipeline([long("One", bundleID: "com.apple.keychainaccess")])
    let source = ScreenTextSource(pipeline: pipeline, interval: 60, isTrusted: { true })
    let report = await source.tick()
    guard case .captured(.excluded, _) = report else {
        Issue.record("Expected an excluded window")
        return
    }
    #expect(await source.statusDetails() == [off])
}

private final class Answers: @unchecked Sendable {
    var trusted = true
    var away = false
}

@Test func theLongWindowNoteGoesAwayWithoutPermissionOrWhileAway() async throws {
    let answers = Answers()
    let (pipeline, _) = try makePipeline([long("One"), long("Two")])
    let source = ScreenTextSource(
        pipeline: pipeline,
        interval: 60,
        isTrusted: { answers.trusted },
        isAway: { answers.away }
    )
    await source.tick()
    #expect(await source.statusDetails() == [off, note])
    answers.trusted = false
    await source.tick()
    #expect(await source.statusDetails() == [off])

    answers.trusted = true
    await source.tick()
    #expect(await source.statusDetails() == [off, note])
    answers.away = true
    await source.tick()
    #expect(await source.statusDetails() == [off])
}
