import Foundation
import RecallCore
import RecallKit
import RecallStorage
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
    let controller = makeController()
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
@Test(arguments: [-360, -8, 0])
func menuDeletionChecksTheReportedSaveEvenWhileLocked(offset: Int) async throws {
    let controller = makeController()
    let folder = controller.control.dataDirectory
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let deleter = RecentDeleter(database: database, mediaFolder: MediaFolder(dataDirectory: folder))
    controller.update { $0.isDatabaseOpen = true }
    let moment = Moment(
        timestamp: start.addingTimeInterval(Double(offset)),
        appName: "Notes",
        bundleID: "example.notes",
        windowTitle: "Draft",
        text: "New",
        source: .accessibility
    )
    func save() throws {
        try database.moments.insert(moment)
        controller.show(.captured(.saved(moment), momentCount: 1))
    }
    if offset < 0 {
        try save()
        #expect(throws: StorageError.self) {
            _ = try deleter.delete(from: start, to: start)
        }
        await controller.verifyScreenSave(in: database.moments) { true }
        #expect(controller.state.lastScreenText == moment.timestamp)
    }
    try deleter.deleteLast(minutes: 5, now: start)
    if offset == 0 { try save() }
    controller.update { $0.isAway = true }
    await controller.verifyScreenSave(in: database.moments) { false }
    #expect(controller.state.lastScreenText == moment.timestamp)
    await controller.verifyScreenSave(in: database.moments) { true }
    controller.update { $0.isAway = false }
    controller.show(.captured(.unchanged, momentCount: 0))
    let expected = offset == -360 ? "Screen 6m ago" : (offset == 0 ? "Screen 0s ago" : nil)
    #expect(controller.state.savedAges(at: start) == expected)
}

@MainActor
@Test(arguments: [false, true])
func cleanupChecksTheLastScreenSaveBeforeResume(budgetOnly: Bool) async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let app = AppDelegate()
    let controller = AppController(control: RecordingControl(dataDirectory: context.dataDirectory))
    app.controller = controller
    app.context = context
    app.databaseWatch = DatabaseFileWatch(dataDirectory: context.dataDirectory)
    try #require(app.databaseWatch != nil)
    controller.update { $0.isDatabaseOpen = true }
    let moment = Moment(
        timestamp: start,
        appName: "Notes",
        bundleID: "example.notes",
        windowTitle: "Draft",
        text: "Test",
        source: .accessibility
    )
    try context.database.moments.insert(moment)
    controller.show(.captured(.saved(moment), momentCount: 1))
    try controller.perform(.pause)
    var report = RetentionReport(policy: context.retention, dryRun: false)
    if budgetOnly {
        report.budget = BudgetReport(budget: 1, before: 2, after: 1, deletesOldText: true)
        report.budget?.textRecords = 1
    } else {
        report.textRecords = 1
    }
    await app.checkScreenSave(after: report, in: context)
    #expect(controller.state.lastScreenText == start)
    try context.database.moments.delete(from: start, to: start + 1)
    var preview = report
    preview.dryRun = true
    await app.checkScreenSave(after: preview, in: context)
    await app.checkScreenSave(
        after: RetentionReport(policy: context.retention, dryRun: false),
        in: context
    )
    #expect(controller.state.lastScreenText == start)
    let replacement = try PanelSearchFixture()
    defer { replacement.clean() }
    app.context = replacement.context
    await app.checkScreenSave(after: report, in: context)
    #expect(controller.state.lastScreenText == start)
    app.context = context
    await app.checkScreenSave(after: report, in: context)
    try controller.perform(.resume)
    controller.show(.captured(.nothingOnScreen, momentCount: 0))
    #expect(controller.state.savedAges(at: start + 86401) == nil)
}
