import Foundation
import RecallCore
import RecallTestSupport
import Testing

@testable import RecallApp
@testable import RecallKit

@MainActor
private struct FirstLaunch {
    let folder: URL
    let controller: AppController
    let pauseSaved: Bool

    init(older: RecordingState?) throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let control = RecordingControl(dataDirectory: folder)
        if let older { try control.write(older) }
        controller = AppController(control: control)
        try Self.allowSaving(false, in: folder)
        pauseSaved = controller.pauseIfFirstLaunch(record: nil)
        try Self.allowSaving(true, in: folder)
    }

    static func allowSaving(_ allowed: Bool, in folder: URL) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: allowed ? 0o700 : 0o500],
            ofItemAtPath: folder.path
        )
    }

    func skip() throws {
        try OnboardingChoice.skip(
            leaving: OnboardingRecord(skipped: []),
            firstPauseSaved: pauseSaved,
            in: folder
        )
    }

    var mayStart: Bool { (try? OnboardingRecord.checkCaptureStart(in: folder)) != nil }

    func finish() {
        try? Self.allowSaving(true, in: folder)
        try? FileManager.default.removeItem(at: folder)
    }
}

@MainActor
@Test(arguments: [nil, RecordingState(), RecordingState(visualRecordEnabled: false)])
func skipSavesThePauseThatFailedAtFirstLaunch(older: RecordingState?) throws {
    let launch = try FirstLaunch(older: older)
    defer { launch.finish() }
    #expect(!launch.pauseSaved)
    #expect(!launch.mayStart)

    try launch.skip()

    var wanted = older ?? RecordingState()
    wanted.paused = true
    #expect(try launch.controller.control.read() == wanted)
    #expect(OnboardingRecord.load(from: launch.folder) != nil)
    #expect(launch.mayStart)
    let relaunched = AppController(control: RecordingControl(dataDirectory: launch.folder))
    #expect(relaunched.state.control == wanted)
}

@MainActor
@Test(arguments: [nil, RecordingState()])
func skipThatCannotSaveThePauseLeavesSetupUnfinished(older: RecordingState?) throws {
    let launch = try FirstLaunch(older: older)
    defer { launch.finish() }
    try FirstLaunch.allowSaving(false, in: launch.folder)

    #expect(throws: (any Error).self) { try launch.skip() }
    try FirstLaunch.allowSaving(true, in: launch.folder)

    #expect(OnboardingRecord.load(from: launch.folder) == nil)
    #expect(!launch.mayStart)
    try launch.skip()
    #expect(try launch.controller.control.read().paused)
    #expect(launch.mayStart)
}

@MainActor
@Test func retryAfterAFailedFirstPauseDoesNotRecord() throws {
    let launch = try FirstLaunch(older: RecordingState())
    defer { launch.finish() }
    var starts = 0
    func start() {
        guard launch.mayStart else {
            launch.controller.update {
                $0.openFailure = "synthetic"
                $0.initialPauseUnconfirmed = true
            }
            return
        }
        starts += 1
    }
    start()
    launch.controller.retryStartup(start)
    #expect(starts == 0)

    try launch.skip()
    launch.controller.retryStartup(start)
    #expect(starts == 1)
    #expect(try launch.controller.control.read().paused)
}

@Test(arguments: [true, false])
func skipLeavesRecordingAsItIsOnceSetupWasDone(paused: Bool) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let control = RecordingControl(dataDirectory: folder)
    try control.write(RecordingState(paused: paused))
    try OnboardingRecord(skipped: []).save(in: folder)

    try OnboardingChoice.skip(
        leaving: OnboardingRecord(skipped: [.microphone]),
        firstPauseSaved: true,
        in: folder
    )

    #expect(try control.read() == RecordingState(paused: paused))
    #expect(OnboardingRecord.load(from: folder)?.skipped == [.microphone])
}

@Test func skipKeepsAResumeChosenFromTheMenu() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let control = RecordingControl(dataDirectory: folder)
    try control.write(RecordingState())

    try OnboardingChoice.skip(
        leaving: OnboardingRecord(skipped: []),
        firstPauseSaved: true,
        in: folder
    )

    #expect(try control.read() == RecordingState())
}

@Test func skipSavesAPauseWhenTheFileHasGone() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }

    try OnboardingChoice.skip(
        leaving: OnboardingRecord(skipped: []),
        firstPauseSaved: true,
        in: folder
    )

    #expect(try RecordingControl(dataDirectory: folder).read() == RecordingState(paused: true))
}

@MainActor
@Test func aSkipThatCannotBeSavedSaysSoInTheWindow() throws {
    let launch = try FirstLaunch(older: RecordingState())
    defer { launch.finish() }
    let model = OnboardingModel(
        loginItem: LoginItem(service: FakeLoginItemService()),
        check: {
            PermissionReport(
                accessibility: .granted,
                screenRecording: .granted,
                microphone: .granted
            )
        }
    )
    try FirstLaunch.allowSaving(false, in: launch.folder)
    #expect(!model.skip(firstPauseSaved: launch.pauseSaved, in: launch.folder))
    #expect(model.startError == OnboardingModel.skipFailed)

    try FirstLaunch.allowSaving(true, in: launch.folder)
    #expect(model.skip(firstPauseSaved: launch.pauseSaved, in: launch.folder))
    #expect(model.startError == nil)
    #expect(try launch.controller.control.read() == RecordingState(paused: true))
}

@MainActor
@Test func skipSavesThePauseEvenIfAFailedStartLeftARecord() throws {
    let launch = try FirstLaunch(older: RecordingState())
    defer { launch.finish() }
    try OnboardingRecord(skipped: []).save(in: launch.folder)

    try launch.skip()

    #expect(try launch.controller.control.read() == RecordingState(paused: true))
}

@MainActor
@Test func aSkipWithUnreadableSwitchesPointsToTheMenu() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let control = RecordingControl(dataDirectory: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{not json".utf8).write(to: control.fileURL)
    let model = OnboardingModel(
        loginItem: LoginItem(service: FakeLoginItemService()),
        check: {
            PermissionReport(
                accessibility: .granted,
                screenRecording: .granted,
                microphone: .granted
            )
        }
    )

    #expect(!model.skip(firstPauseSaved: true, in: folder))

    #expect(model.startError == OnboardingModel.skipUnreadable)
    #expect(OnboardingRecord.load(from: folder) == nil)
}

@Test func aFailedStartAfterSetupKeepsTheOlderRecord() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let control = RecordingControl(dataDirectory: folder)
    try OnboardingRecord(skipped: [.microphone]).save(in: folder)
    try FileManager.default.createDirectory(
        at: control.fileURL,
        withIntermediateDirectories: true
    )

    #expect(throws: (any Error).self) { try OnboardingChoice.start(skipped: [], in: folder) }

    #expect(OnboardingRecord.load(from: folder)?.skipped == [.microphone])
}

@MainActor
@Test func skipAfterAFailedStartStillSavesThePause() throws {
    let launch = try FirstLaunch(older: RecordingState())
    defer { launch.finish() }
    try FirstLaunch.allowSaving(false, in: launch.folder)
    #expect(throws: (any Error).self) {
        try OnboardingChoice.start(skipped: [], in: launch.folder)
    }
    try FirstLaunch.allowSaving(true, in: launch.folder)
    #expect(OnboardingRecord.load(from: launch.folder) == nil)
    #expect(!launch.mayStart)

    try launch.skip()

    #expect(try launch.controller.control.read() == RecordingState(paused: true))
    #expect(launch.mayStart)
}

@MainActor
@Test func aStartThatFailsWhileTheFileIsLockedLeavesSetupUnfinished() throws {
    let launch = try FirstLaunch(older: RecordingState())
    defer { launch.finish() }
    let file = launch.controller.control.fileURL.path
    try #require(chflags(file, UInt32(UF_IMMUTABLE)) == 0)
    defer { chflags(file, 0) }

    #expect(throws: (any Error).self) {
        try OnboardingChoice.start(skipped: [], in: launch.folder)
    }
    #expect(throws: (any Error).self) { try launch.skip() }

    #expect(OnboardingRecord.load(from: launch.folder) == nil)
    #expect(!launch.mayStart)
    try #require(chflags(file, 0) == 0)
    try launch.skip()
    #expect(try launch.controller.control.read().paused)
}

@MainActor
@Test func startOnAFirstLaunchRecordsWithVideoEvenAfterAFailure() throws {
    let launch = try FirstLaunch(older: nil)
    defer { launch.finish() }
    try FirstLaunch.allowSaving(false, in: launch.folder)
    #expect(throws: (any Error).self) {
        try OnboardingChoice.start(skipped: [], in: launch.folder)
    }
    try FirstLaunch.allowSaving(true, in: launch.folder)

    try OnboardingChoice.start(skipped: [], in: launch.folder)

    #expect(try launch.controller.control.read() == RecordingState())
    #expect(OnboardingRecord.load(from: launch.folder) != nil)
}

@Test func startAfterSetupLeavesUnknownVideoOff() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try OnboardingRecord(skipped: []).save(in: folder)

    try OnboardingChoice.start(skipped: [], in: folder)

    let state = try RecordingControl(dataDirectory: folder).read()
    #expect(!state.paused && !state.visualRecordEnabled && state.videoIsUnknown)
}
