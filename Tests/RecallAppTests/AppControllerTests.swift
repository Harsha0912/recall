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

@MainActor
@Test func pausingFromTheTerminalDuringATimedPauseKeepsItPaused() throws {
    let controller = makeController()
    try controller.perform(.pauseFor(minutes: 15), now: start)

    try controller.control.update { $0.paused = true }
    try controller.resumeIfTimedPauseEnded(now: start.addingTimeInterval(16 * 60))

    #expect(try controller.control.read().paused)
}

@MainActor
@Test func aTimedPauseResumesAfterTheAppRestarts() throws {
    let first = makeController()
    try first.perform(.pauseFor(minutes: 15), now: start)

    let second = AppController(control: first.control)
    #expect(second.state.pausedUntil == start.addingTimeInterval(900))
    try second.resumeIfTimedPauseEnded(now: start.addingTimeInterval(900))

    #expect(try !second.control.read().paused)
}

@MainActor
@Test func theFirstLaunchPauseShowsResumeInTheMenu() throws {
    let controller = makeController()
    defer { try? FileManager.default.removeItem(at: controller.control.dataDirectory) }

    controller.pauseIfFirstLaunch(record: nil)

    #expect(try controller.control.read().paused)
    #expect(controller.state.control.paused)
    let titles = MenuModel.entries(for: controller.state).compactMap { entry -> String? in
        if case .button(let button) = entry { return button.title }
        return nil
    }
    #expect(titles.contains("Resume recording"))
    try controller.perform(.togglePause)
    #expect(try !controller.control.read().paused)
}

@MainActor
@Test func theFirstLaunchPauseDropsAnOldTimedResume() throws {
    let controller = makeController()
    defer { try? FileManager.default.removeItem(at: controller.control.dataDirectory) }
    try controller.perform(.pauseFor(minutes: 15), now: start)

    controller.pauseIfFirstLaunch(record: nil)
    try controller.resumeIfTimedPauseEnded(now: start.addingTimeInterval(3600))

    #expect(try controller.control.read().paused)
}

@MainActor
@Test func aLaterLaunchAfterOnboardingDoesNotPause() throws {
    let controller = makeController()
    defer { try? FileManager.default.removeItem(at: controller.control.dataDirectory) }

    controller.pauseIfFirstLaunch(record: OnboardingRecord(skipped: []))

    #expect(try !controller.control.read().paused)
    #expect(!controller.state.control.paused)
}

private actor SignInSource: CaptureSource {
    nonisolated let name = "Sign in"
    private(set) var state = RecordingState()
    func start() async throws {}
    func stop() async {}
    func statusLine() async -> String { "" }
    func apply(_ state: RecordingState) async { self.state = state }
}

@MainActor
@Test(arguments: [false, true], [false, true])
func driveHoldsCaptureBeforeOpeningTheBrowserAndOnCancellation(
    cancelled: Bool,
    attemptedResume: Bool
) async throws {
    let controller = makeController()
    let control = controller.control
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    let source = SignInSource()
    let live = LiveSources(sources: [AwayAwareSource(wrapping: source, gate: AwayGate())])
    try control.write(RecordingState(callMode: true))
    await live.start(control: control)
    var opened = false
    do {
        try await controller.withDriveSignIn(sources: live) {
            opened = true
            #expect(try control.read().paused)
            #expect(await source.state.isStopped)
            #expect(await !source.state.discardsBufferedMedia)
            if attemptedResume {
                try controller.perform(.resume)
                await live.apply(try control.read())
            }
            #expect(await !source.state.recordsScreen)
            #expect(await !source.state.recordsSystemAudio)
            if cancelled { throw CancellationError() }
        }
        #expect(!cancelled)
    } catch is CancellationError {
        #expect(cancelled)
    }
    #expect(opened)
    #expect(try control.read().paused == cancelled)
    #expect(await source.state.isStopped == cancelled)
    #expect(await !source.state.discardsBufferedMedia)
    try controller.perform(.pause)
    #expect(try control.read().discardsBufferedMedia)
    await live.stop()
}

@MainActor
@Test func explicitPauseDuringDriveSignInStillDiscardsAndStaysPaused() async throws {
    let controller = makeController()
    defer { try? FileManager.default.removeItem(at: controller.control.dataDirectory) }
    let source = SignInSource()
    let live = LiveSources(sources: [source])
    await live.start(control: controller.control)
    try await controller.withDriveSignIn(sources: live) {
        try controller.perform(.pause)
    }
    #expect(try controller.control.read().paused)
    #expect(await source.state.discardsBufferedMedia)
    await live.stop()
}

@MainActor
@Test func failedDriveCancellationSaveNeedsASuccessfulExplicitResume() async throws {
    let controller = makeController()
    let control = controller.control
    let manager = FileManager.default
    defer { try? manager.removeItem(at: control.dataDirectory) }
    let source = SignInSource()
    let live = LiveSources(sources: [source])
    do {
        try await controller.withDriveSignIn(sources: live) {
            try controller.perform(.resume)
            try manager.removeItem(at: control.fileURL)
            try manager.createDirectory(at: control.fileURL, withIntermediateDirectories: false)
            throw CancellationError()
        }
        Issue.record("Expected a failed pause save")
    } catch is DrivePauseSaveError {}
    #expect(controller.state.control.paused)
    #expect(MenuModel.entries(for: controller.state).contains(.info(DrivePauseSaveError.message)))
    #expect(throws: RecordingControlError.self) { try controller.perform(.resume) }
    try manager.removeItem(at: control.fileURL)
    try control.write(RecordingState())
    controller.controlChanged(try control.read())
    try controller.perform(.toggleCallMode)
    await live.apply(try control.read())
    #expect(controller.state.control.paused)
    #expect(await source.state.isStopped)
    #expect(await !source.state.discardsBufferedMedia)
    try controller.perform(.resume)
    for _ in 0..<100 {
        if await !source.state.isStopped { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await source.state.recordsScreen)
    #expect(await source.state.recordsSystemAudio)
    #expect(!controller.state.drivePauseRecovery)
    #expect(!controller.state.control.paused)
}
