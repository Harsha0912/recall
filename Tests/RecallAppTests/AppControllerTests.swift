import Foundation
import RecallCore
import RecallKit
import RecallStorage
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
@Test func theFirstSaveEndsTheOfferToFinishSetup() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-app-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let database = try RecallDatabase(
        databaseURL: folder.appendingPathComponent("recall.db"),
        keyStore: InMemoryKeyStore()
    )
    let controller = makeController()
    try controller.perform(.pause)
    controller.update {
        $0.isDatabaseOpen = true
        $0.hasEverSaved = false
        $0.learnEarlierHistory(false)
    }
    await controller.noticeFirstSave(in: database)
    #expect(controller.state.isSetupUnfinished)

    _ = try database.pins.insert(Pin(time: start, app: "Notes", title: "Generated"))
    await controller.noticeFirstSave(in: database)
    #expect(controller.state.hasEverSaved == true)
    #expect(!controller.state.isSetupUnfinished)

    _ = try database.deleteRecords(from: .distantPast, to: .distantFuture)
    await controller.noticeFirstSave(in: database)
    #expect(controller.state.hasEverSaved == true)

    controller.update { $0.hasEverSaved = nil }
    await controller.noticeFirstSave(in: database)
    #expect(controller.state.hasEverSaved == nil)
}

@MainActor
@Test(arguments: ["new", "older", "unreadable", "other folder"])
func onlySomeoneWithoutOlderRecordingsIsOfferedSetup(_ history: String) async throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory
        .appendingPathComponent("recall-app-tests-\(UUID().uuidString)")
    let day = folder.appendingPathComponent("media/audio/2020-05-05")
    defer {
        try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: day.path)
        try? files.removeItem(at: folder)
    }
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    let database = try RecallDatabase(
        databaseURL: folder.appendingPathComponent("recall.db"),
        keyStore: InMemoryKeyStore()
    )
    let other = folder.appendingPathComponent("other")
    if history == "other folder" {
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("generated".utf8).write(to: other.appendingPathComponent("recall.db"))
    }
    if ["older", "unreadable"].contains(history) {
        try files.createDirectory(at: day, withIntermediateDirectories: true)
        let file = day.appendingPathComponent("\(UUID().uuidString).m4a.enc")
        try Data("generated".utf8).write(to: file)
        try files.setAttributes(
            [.creationDate: Date() - 86_400, .modificationDate: Date() - 86_400],
            ofItemAtPath: file.path
        )
    }
    if history == "unreadable" {
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: day.path)
    }
    let controller = makeController()
    try controller.perform(.pause)
    controller.update {
        $0.isDatabaseOpen = true
        $0.hasEverSaved = false
    }
    #expect(!controller.state.isSetupUnfinished)

    await controller.lookForEarlierHistory(
        in: database,
        dataDirectory: folder,
        otherFolder: { other },
        isCurrent: { false }
    )
    #expect(controller.state.hasEarlierHistory == nil)
    await controller.lookForEarlierHistory(
        in: database,
        dataDirectory: folder,
        otherFolder: { Thread.isMainThread ? nil : other }
    )

    let expected: [String: Bool] = ["new": false, "older": true, "other folder": true]
    #expect(controller.state.hasEarlierHistory == expected[history])
    #expect(controller.state.isSetupUnfinished == (history == "new"))
    #expect(controller.state.reopenAction == (history == "new" ? .finishSetup : .openSearchPage))
}

@MainActor
@Test func aSavedScreenEndsTheOfferToFinishSetupAtOnce() {
    let controller = makeController()
    controller.update { $0.hasEverSaved = false }
    controller.show(.captured(.unchanged, momentCount: 0))
    #expect(controller.state.hasEverSaved == false)

    let moment = Moment(
        timestamp: start,
        appName: "Notes",
        bundleID: "example.notes",
        windowTitle: "Draft",
        text: "generated",
        source: .accessibility
    )
    controller.show(.captured(.saved(moment), momentCount: 1))
    #expect(controller.state.hasEverSaved == true)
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
@Test func theMicrophoneSwitchIsSavedAndShown() throws {
    let controller = makeController()
    defer { try? FileManager.default.removeItem(at: controller.control.dataDirectory) }
    #expect(controller.state.control.microphoneEnabled)
    try controller.perform(.toggleMicrophone)
    #expect(try !controller.control.read().microphoneEnabled)
    var rows = SettingsSection.sound.groups(SettingsSection.sound.entries(for: controller.state))
        .flatMap(\.rows)
    #expect(rows.first?.action == .control(.toggleMicrophone))
    guard case .toggle(let off, _)? = rows.first else { return #expect(Bool(false)) }
    #expect(!off.isChecked)
    try controller.perform(.toggleMicrophone)
    rows = SettingsSection.sound.groups(SettingsSection.sound.entries(for: controller.state))
        .flatMap(\.rows)
    guard case .toggle(let on, _)? = rows.first else { return #expect(Bool(false)) }
    #expect(on.isChecked)
}

@MainActor
@Test func aNewInstallKeepsTheMicrophoneOn() throws {
    let controller = makeController()
    defer { try? FileManager.default.removeItem(at: controller.control.dataDirectory) }
    try FileManager.default.removeItem(at: controller.control.fileURL)
    controller.pauseIfFirstLaunch(record: nil)
    let saved = try controller.control.read()
    #expect(saved.paused && saved.microphoneEnabled && saved.visualRecordEnabled)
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
    #expect(try !controller.control.read().microphoneEnabled)
    let left = buttons().filter { $0.title.contains("Lost") }
    #expect(left.map(\.title) == ["Microphone Is Off: Saved Choice Lost…"])
    #expect(left.first?.action == .settings(.sound))

    try controller.perform(.toggleMicrophone)
    let chosen = try controller.control.read()
    #expect(chosen.recordsMicrophone && chosen.visualRecordEnabled && !chosen.paused)
    #expect(controller.state.lostChoiceNotice == nil)
}

@MainActor
@Test(arguments: [false, true])
func aPauseThatCannotBeSavedStillPausesTheApp(timed: Bool) throws {
    let controller = makeController()
    let folder = controller.control.dataDirectory
    let observation = controller.control.observe(every: 600) { _ in }
    func allowSaving(_ allowed: Bool) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: allowed ? 0o700 : 0o500],
            ofItemAtPath: folder.path
        )
    }
    defer {
        observation.cancel()
        try? allowSaving(true)
        try? FileManager.default.removeItem(at: folder)
    }
    var told: [Bool] = []
    controller.onSave = { told.append(controller.control.currentOrPaused().paused) }
    try allowSaving(false)

    #expect(throws: RecordingControlError.self) {
        try controller.perform(timed ? .pauseFor(minutes: 15) : .pause, now: start)
    }

    #expect(told == [true])
    #expect(controller.state.control.paused)
    #expect(controller.state.pausedUntil == (timed ? start.addingTimeInterval(900) : nil))
    #expect(MenuModel.entries(for: controller.state).contains(.info(UnsavedPause.notice)))
    #expect(UpdateWait.keepingPause(controller.control) == .unsavedPause)
    let end = controller.state.pausedUntil
    let words = UnsavedPause.words(until: end)
    let tooltip = StatusIconModel(state: controller.state).tooltip
    #expect(tooltip.contains("the pause isn’t saved"))
    if let end {
        #expect(words.contains("paused until \(MenuState.time(end)) or until you resume"))
        #expect(tooltip.contains(MenuState.time(end)))
    } else {
        #expect(words.contains("paused until you resume"))
    }
    #expect(throws: InitialCaptureError.self) {
        try OnboardingRecord.checkCaptureStart(in: folder)
    }

    if timed {
        try controller.resumeIfTimedPauseEnded(now: start.addingTimeInterval(899))
        #expect(controller.state.control.paused)
        try controller.resumeIfTimedPauseEnded(now: start.addingTimeInterval(900))
    } else {
        try controller.perform(.resume)
    }
    #expect(told == [true, false])
    #expect(controller.state.control == RecordingState())
    #expect(controller.state.lostChoiceNotice == nil)
    #expect(UpdateWait.keepingPause(controller.control) == nil)
}

@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [true, false])
func theMenuNoticesThatAnotherWayUndidItsClick(clicksPause: Bool) async throws {
    let controller = makeController(saved: RecordingState(paused: !clicksPause))
    let control = controller.control
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    let watcher = control.observe { state in
        Task { @MainActor in controller.controlChanged(state) }
    }
    defer { watcher.cancel() }
    controller.follow(watcher)

    try controller.perform(clicksPause ? .pause : .resume)
    #expect(controller.state.control.paused == clicksPause)
    try control.update { $0.paused = !clicksPause }

    while controller.state.control.paused == clicksPause {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(controller.state.control == control.currentOrPaused())
}

private func unlessOvertaken(_ change: () throws -> Void) throws {
    do {
        try change()
    } catch let error as RecordingControlError where error.isUnsavedChange {}
}

@MainActor
private final class Deliveries {
    var count = 0
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func quickChangesFromTheMenuAndAnotherWaySettleOnTheFile() async throws {
    let controller = makeController()
    let control = controller.control
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    let told = Deliveries()
    let watcher = control.observe { state in
        Task { @MainActor in
            told.count += 1
            controller.controlChanged(state)
        }
    }
    defer { watcher.cancel() }
    controller.follow(watcher)

    let another = Task.detached {
        for step in 0..<90 {
            try unlessOvertaken {
                _ = try control.update {
                    $0.paused = step.isMultiple(of: 3)
                    $0.callMode = step.isMultiple(of: 2)
                }
            }
            try await Task.sleep(for: .milliseconds(13))
        }
    }
    for step in 0..<60 {
        try unlessOvertaken {
            try controller.perform(step.isMultiple(of: 2) ? .pause : .resume)
        }
        try await Task.sleep(for: .milliseconds(20))
    }
    try await another.value

    while controller.state.control != control.currentOrPaused() {
        try await Task.sleep(for: .milliseconds(20))
    }
    let before = told.count
    try await Task.sleep(for: .seconds(3))
    #expect(told.count - before <= 2)
    #expect(controller.state.control == control.currentOrPaused())
}
