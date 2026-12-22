import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallApp

@MainActor
private func makeController(saved: RecordingState? = RecordingState()) -> AppController {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-app-tests-\(UUID().uuidString)")
    let control = RecordingControl(dataDirectory: folder)
    if let saved { try? control.write(saved) }
    return AppController(control: control)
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

    try controller.perform(.togglePause, now: start)
    #expect(try controller.control.read().paused)
    try controller.perform(.togglePause, now: start)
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
@Test func theHotKeyDoesNotShortenAPauseTheAppHasNotSeenYet() throws {
    let controller = makeController()
    defer { try? FileManager.default.removeItem(at: controller.control.dataDirectory) }
    try controller.control.update { $0.paused = true }

    try controller.perform(.togglePause, now: start)

    #expect(try controller.control.read() == RecordingState(paused: true))
    #expect(controller.state.pausedUntil == nil)
}

@MainActor
@Test func theHotKeyMakesAShorterPauseItHasNotSeenAnHour() throws {
    let controller = makeController()
    defer { try? FileManager.default.removeItem(at: controller.control.dataDirectory) }
    try controller.control.update { $0.pause(until: start.addingTimeInterval(60)) }

    try controller.perform(.togglePause, now: start)

    #expect(try controller.control.read().pausedUntil == start.addingTimeInterval(3_600))
}

@MainActor
@Test func turningCallModeOffNeverTurnsItBackOn() throws {
    let controller = makeController()
    defer { try? FileManager.default.removeItem(at: controller.control.dataDirectory) }
    try controller.perform(.toggleCallMode)
    try controller.control.update { $0.callMode = false }

    try controller.perform(.toggleCallMode)

    #expect(try !controller.control.read().callMode)
}

@MainActor
@Test func theHotKeyPausesForAnHourThenRecordingResumesOnItsOwn() throws {
    let controller = makeController()

    try controller.perform(.togglePause, now: start)
    #expect(try controller.control.read().paused)
    #expect(controller.state.pausedUntil == start.addingTimeInterval(3_600))

    try controller.resumeIfTimedPauseEnded(now: start.addingTimeInterval(3_599))
    #expect(try controller.control.read().paused)

    try controller.resumeIfTimedPauseEnded(now: start.addingTimeInterval(3_600))
    #expect(try !controller.control.read().paused)
}

@MainActor
@Test func theHotKeyResumesATimedPauseAndDropsItsTimer() throws {
    let controller = makeController()

    try controller.perform(.togglePause, now: start)
    try controller.perform(.togglePause, now: start.addingTimeInterval(60))

    #expect(try !controller.control.read().paused)
    #expect(controller.state.pausedUntil == nil)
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
    let controller = makeController(saved: nil)
    defer { try? FileManager.default.removeItem(at: controller.control.dataDirectory) }

    controller.pauseIfFirstLaunch(record: nil)

    #expect(try controller.control.read().paused)
    #expect(controller.state.control.paused)
    let titles = MenuModel.entries(for: controller.state).compactMap { entry -> String? in
        if case .button(let button) = entry { return button.title }
        return nil
    }
    #expect(titles.contains("Resume Recording"))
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

@MainActor
@Test func onlySavedAndUpdatedScreenTextAdvanceTheMenuTime() {
    let controller = makeController()
    var moment = Moment(
        timestamp: start,
        appName: "Notes",
        bundleID: "example.notes",
        windowTitle: "Draft",
        text: "Test",
        source: .accessibility
    )
    controller.show(.captured(.saved(moment), momentCount: 1))
    #expect(controller.state.lastScreenText == start)
    moment.updatedAt = start.addingTimeInterval(5)
    controller.show(.captured(.updated(moment), momentCount: 1))
    controller.show(.captured(.unchanged, momentCount: 1))
    controller.show(.captured(.nothingOnScreen, momentCount: 1))
    #expect(controller.state.lastScreenText == moment.updatedAt)
}

@MainActor
@Test func theFirstLaunchKeepsScreenVideoOn() throws {
    let controller = makeController(saved: nil)
    defer { try? FileManager.default.removeItem(at: controller.control.dataDirectory) }

    controller.pauseIfFirstLaunch(record: nil)

    #expect(try controller.control.read() == RecordingState(paused: true))
    #expect(controller.state.lostChoiceNotice == nil)
}

@MainActor
@Test func lostChoicesShowOneNoticeAndResumingLeavesVideoOff() throws {
    let controller = makeController(saved: nil)
    defer { try? FileManager.default.removeItem(at: controller.control.dataDirectory) }
    controller.pauseIfFirstLaunch(record: OnboardingRecord(skipped: []))
    func buttons() -> [MenuButton] {
        MenuModel.entries(for: controller.state).compactMap { entry in
            if case .button(let button) = entry { button } else { nil }
        }
    }

    #expect(controller.state.phase == .paused(until: nil))
    #expect(buttons().filter { $0.title.contains("Lost") }.count == 1)
    #expect(buttons().first { $0.title.contains("Lost") }?.action == .settings(.recording))
    #expect(buttons().contains { $0.action == .control(.resume) && $0.isEnabled })

    try controller.perform(.resume)
    let resumed = try controller.control.read()
    #expect(!resumed.paused && !resumed.visualRecordEnabled)
    #expect(buttons().filter { $0.title.contains("Lost") }.count == 1)

    try controller.perform(.toggleVisualRecord)
    #expect(try controller.control.read() == RecordingState())
    #expect(controller.state.lostChoiceNotice == nil)
}
