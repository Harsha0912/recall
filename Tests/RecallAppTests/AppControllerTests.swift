import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallApp

@MainActor
private func makeController() -> AppController {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-app-tests-\(UUID().uuidString)")
    return AppController(control: RecordingControl(dataDirectory: folder))
}

private let start = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor
@Test func aTimedPauseResumesOnItsOwnWhenItsTimeIsUp() throws {
    let controller = makeController()

    try controller.perform(.pauseFor(minutes: 15), now: start)
    #expect(try controller.control.read().paused)
    #expect(controller.state.pausedUntil == start.addingTimeInterval(900))

    try controller.resumeIfTimedPauseEnded(now: start.addingTimeInterval(899))
    #expect(try controller.control.read().paused)

    try controller.resumeIfTimedPauseEnded(now: start.addingTimeInterval(900))
    #expect(try !controller.control.read().paused)
    #expect(controller.state.pausedUntil == nil)
}

@MainActor
@Test func choosingPauseYourselfCancelsTheTimedResume() throws {
    let controller = makeController()
    try controller.perform(.pauseFor(minutes: 60), now: start)
    try controller.perform(.pause, now: start.addingTimeInterval(10))

    try controller.resumeIfTimedPauseEnded(now: start.addingTimeInterval(7_200))

    #expect(try controller.control.read().paused)
}

@MainActor
@Test func resumingFromTheTerminalCancelsTheTimedResume() throws {
    let controller = makeController()
    try controller.perform(.pauseFor(minutes: 15), now: start)

    // `recall resume`, then `recall pause` again, both from a terminal.
    controller.controlChanged(try controller.control.update { $0.paused = false })
    controller.controlChanged(try controller.control.update { $0.paused = true })
    try controller.resumeIfTimedPauseEnded(now: start.addingTimeInterval(3_600))

    #expect(try controller.control.read().paused)
}

@MainActor
@Test func theHotKeyFlipsPauseAndTheMenuFlipsTheOtherSwitches() throws {
    let controller = makeController()
    var changes = 0
    controller.onChange = { _ in changes += 1 }

    try controller.perform(.togglePause)
    #expect(try controller.control.read().paused)
    try controller.perform(.togglePause)
    #expect(try !controller.control.read().paused)
    try controller.perform(.toggleCallMode)
    try controller.perform(.toggleVisualRecord)

    let saved = try controller.control.read()
    #expect(saved.callMode)
    #expect(!saved.visualRecordEnabled)
    #expect(controller.state.control == saved)
    #expect(changes == 4)
}

@MainActor
@Test func screenTextTicksSetTheMomentCountAndIgnorePausedTicks() {
    let controller = makeController()
    controller.show(.captured(.unchanged, momentCount: 7))
    controller.show(.paused)
    #expect(controller.state.lastTick == .recording)
    #expect(controller.state.momentCount == 7)
    controller.show(.needsPermission)
    #expect(controller.state.phase == .needsPermission)
}

/// "Pause for 15 minutes", then `recall pause` (or POST /v1/control) while
/// already paused: the user chose to stay paused, so the timer must not
/// resume. Only the file changes; the app may not even notice a change.
@MainActor
@Test func pausingFromTheTerminalDuringATimedPauseKeepsItPaused() throws {
    let controller = makeController()
    try controller.perform(.pauseFor(minutes: 15), now: start)

    try controller.control.update { $0.paused = true }
    try controller.resumeIfTimedPauseEnded(now: start.addingTimeInterval(16 * 60))

    #expect(try controller.control.read().paused)
}

/// A timed pause outlives a restart of the app: the end time is in
/// `control.json`, so the next app resumes on time.
@MainActor
@Test func aTimedPauseResumesAfterTheAppRestarts() throws {
    let first = makeController()
    try first.perform(.pauseFor(minutes: 15), now: start)

    let second = AppController(control: first.control)
    #expect(second.state.pausedUntil == start.addingTimeInterval(900))
    try second.resumeIfTimedPauseEnded(now: start.addingTimeInterval(900))

    #expect(try !second.control.read().paused)
}
