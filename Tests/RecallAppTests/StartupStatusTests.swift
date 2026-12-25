import Foundation
import OSLog
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

@MainActor
@Test func startupHeartbeatRefreshesPausedPermissionsOnlyWhenDue() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var reads = 0
    let writer = AppStatusWriter(
        dataDirectory: folder,
        logger: Logger(),
        readPermissions: {
            reads += 1
            let grant: PermissionState = reads == 1 ? .denied : .granted
            return PermissionReport(accessibility: grant, screenRecording: grant, microphone: grant)
        },
        readLoginItem: { .disabled }
    )
    var state = MenuState()
    state.control.paused = true
    state.control.pausedUntil = start.addingTimeInterval(900)
    state.recordsPrivateWindows = false
    writer.write(state, now: start)
    let initial = try #require(try AppStatusFile.read(in: folder))
    #expect(initial.state == .paused)
    #expect(initial.message == "Setup pending")
    #expect(!initial.accessibilityTrusted)
    #expect(initial.lastCaptureAt == nil)
    #expect(initial.sources == nil)

    for beat in 1...5 {
        let due = start.addingTimeInterval(Double(beat) * AppStatus.heartbeat)
        writer.refreshStartupIfDue(state, now: due.addingTimeInterval(-1))
        #expect(reads == beat)
        writer.refreshStartupIfDue(state, now: due)
        #expect(reads == beat + 1)
        var expected = initial
        expected.writtenAt = due
        expected.accessibilityTrusted = true
        expected.screenRecording = .granted
        expected.microphone = .granted
        #expect(try AppStatusFile.read(in: folder) == expected)
    }
}

@MainActor
@Test func startupHeartbeatStopsOnFailureOrOpenAndCannotHideStalledCapture() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let later = start.addingTimeInterval(5 * AppStatus.heartbeat)
    var reads = 0
    let writer = AppStatusWriter(
        dataDirectory: folder,
        logger: Logger(),
        readPermissions: {
            reads += 1
            return PermissionReport(
                accessibility: .granted,
                screenRecording: .granted,
                microphone: .granted
            )
        },
        readLoginItem: { .disabled }
    )
    var state = MenuState()
    state.openFailure = "Open failed"
    writer.write(state, now: start)
    writer.refreshStartupIfDue(state, now: later)
    #expect(reads == 1)
    #expect(try AppStatusFile.read(in: folder)?.message == "Open failed")

    state.openFailure = nil
    writer.refreshStartupIfDue(state, now: later)
    #expect(reads == 2)
    #expect(try AppStatusFile.read(in: folder)?.state == .starting)
    state.isDatabaseOpen = true
    state.control.paused = true
    writer.write(state, now: later)
    let stale = later.addingTimeInterval(5 * AppStatus.heartbeat)
    writer.refreshStartupIfDue(state, now: stale)
    #expect(reads == 3)
    #expect(try AppStatusFile.read(in: folder)?.message == nil)

    state.control.paused = false
    state.lastTick = .recording
    writer.captured(at: later)
    writer.write(state, now: later)
    writer.refreshStartupIfDue(state, now: stale)
    #expect(reads == 4)
    let status = try #require(try AppStatusFile.read(in: folder))
    #expect(status.state == .recording)
    #expect(status.lastCaptureAt == later)
    #expect(status.isStale(now: stale, isRunning: { _ in true }))
}

@MainActor
@Test func verificationMicOmissionIsVisibleAtPausedStartup() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let writer = AppStatusWriter(
        dataDirectory: folder,
        logger: Logger(),
        omitsMicrophone: true,
        readPermissions: {
            PermissionReport(
                accessibility: .granted,
                screenRecording: .granted,
                microphone: .granted
            )
        },
        readLoginItem: { .disabled }
    )
    var state = MenuState()
    state.control.paused = true
    writer.write(state)
    let status = try #require(try AppStatusFile.read(in: folder))
    #expect(status.state == .paused)
    #expect(status.microphone == .granted)
    let evidence = "Verification only: microphone omitted, system audio requires Call mode"
    #expect(status.sources == [evidence])
    state.sourceLines = ["Screen paused"]
    writer.write(state)
    #expect(try AppStatusFile.read(in: folder)?.sources == ["Screen paused", evidence])
}

@MainActor
@Test(arguments: [true, false])
func settingsAndStatusShareTheLaunchStamp(verification: Bool) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let writer = AppStatusWriter(
        dataDirectory: folder,
        logger: Logger(),
        omitsMicrophone: false,
        readPermissions: {
            PermissionReport(accessibility: .denied, screenRecording: .denied, microphone: .denied)
        },
        readLoginItem: { .disabled }
    )
    let revision = String(repeating: "abcd1234", count: 5)
    var fields: [String: Any] = [
        "CFBundleShortVersionString": RecallVersion.current,
        "CFBundleVersion": RecallVersion.current,
    ]
    if verification {
        fields["RecallVerificationOnly"] = true
        fields["RecallVerificationRevision"] = revision
    } else {
        fields["RecallSchemaVersion"] = Schema.latestVersion
        fields["RecallRevision"] = revision
    }
    var state = MenuState()
    state.buildStamp = nil
    let title = "Recall \(RecallVersion.current)"
    #expect(SettingsSection.general.entries(for: state).first == .info(title))
    state.buildStamp = try #require(AppBuildStamp(info: fields))
    let suffix = verification ? " (verification only, abcd1234)" : " (abcd1234)"
    #expect(SettingsSection.general.entries(for: state).first == .info(title + suffix))
    writer.write(state)
    let status = try #require(try AppStatusFile.read(in: folder))
    #expect(status.version == RecallVersion.current)
    #expect(status.buildStamp == state.buildStamp)
    #expect(status.buildStamp?.revision == revision)
}

@MainActor
@Test func theStatusIsWrittenAgainWhenTheClockMovesBack() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let writer = AppStatusWriter(
        dataDirectory: folder,
        logger: Logger(),
        readPermissions: {
            PermissionReport(accessibility: .denied, screenRecording: .denied, microphone: .denied)
        },
        readLoginItem: { .disabled }
    )
    var replaced: [Date?] = []
    writer.willReplaceStatus = {
        replaced.append(try? AppStatusFile.read(in: folder)?.writtenAt)
    }
    writer.write(MenuState(), now: start)

    writer.write(MenuState(), now: start.addingTimeInterval(1))
    #expect(try AppStatusFile.read(in: folder)?.writtenAt == start)
    writer.write(MenuState(), now: start.addingTimeInterval(-600))
    #expect(try AppStatusFile.read(in: folder)?.writtenAt == start.addingTimeInterval(-600))
    #expect(replaced == [nil, start])

    writer.write(MenuState(), now: start.addingTimeInterval(-599), evenIfUnchanged: true)
    #expect(try AppStatusFile.read(in: folder)?.writtenAt == start.addingTimeInterval(-599))
}

@MainActor
@Test func theLoginItemIsReadAgainWhenTheClockMovesBack() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var current = LoginItemStatus.enabled
    var reads = 0
    let writer = AppStatusWriter(
        dataDirectory: folder,
        logger: Logger(),
        readPermissions: {
            PermissionReport(accessibility: .denied, screenRecording: .denied, microphone: .denied)
        },
        readLoginItem: {
            reads += 1
            return current
        }
    )
    writer.write(MenuState(), now: start)
    current = .disabled
    writer.write(MenuState(), now: start.addingTimeInterval(59))
    #expect(reads == 1)
    #expect(try AppStatusFile.read(in: folder)?.loginItem == .enabled)

    let back = start.addingTimeInterval(-86_400)
    writer.write(MenuState(), now: back)
    #expect(reads == 2)
    #expect(try AppStatusFile.read(in: folder)?.loginItem == .disabled)

    writer.write(MenuState(), now: back.addingTimeInterval(59))
    #expect(reads == 2)
    writer.write(MenuState(), now: back.addingTimeInterval(61))
    #expect(reads == 3)
}

@MainActor
@Test(arguments: [false, true])
func aTimedHideSurvivesAClockChangeJustBeforeQuittingOrOpening(closed: Bool) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let steady = ContinuousClock.now
    var clock: AppHideClock?
    var wall = start
    var elapsed = 0.0
    func writer() -> AppStatusWriter {
        let writer = AppStatusWriter(
            dataDirectory: folder,
            logger: Logger(),
            readPermissions: {
                PermissionReport(
                    accessibility: .denied,
                    screenRecording: .denied,
                    microphone: .denied
                )
            },
            readLoginItem: { .disabled }
        )
        writer.willReplaceStatus = {
            let instant = steady + .seconds(elapsed)
            var checked =
                clock ?? AppHideClock.resuming(in: folder, now: wall, steady: instant)
            try? checked.check(dataDirectory: folder, now: wall, steady: instant)
            clock = checked
        }
        return writer
    }
    let first = writer()
    first.write(MenuState(), now: wall)
    try ConfigFile.setAppHide("example.vault", duration: .oneHour, dataDirectory: folder, now: wall)
    first.write(MenuState(), now: wall, evenIfUnchanged: true)

    elapsed = 3
    wall = start.addingTimeInterval(-1_800)
    if closed { clock = nil } else { first.write(MenuState(), now: wall) }
    let last = closed ? writer() : first
    last.write(MenuState(), now: wall)

    let filter = try ConfigFile.load(dataDirectory: folder).claudeHidden
    #expect(filter.hides(bundleID: "example.vault", url: nil, at: wall))
    #expect(try AppStatusFile.read(in: folder)?.writtenAt == wall)
}

@MainActor
@Test func theStatusOfThePreviousRunIsKeptBeforeItIsReplaced() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    func run(_ grant: PermissionState) -> AppStatusWriter {
        AppStatusWriter(
            dataDirectory: folder,
            logger: Logger(),
            readPermissions: {
                PermissionReport(accessibility: grant, screenRecording: grant, microphone: grant)
            },
            readLoginItem: { .disabled }
        )
    }
    let first = run(.denied)
    first.write(MenuState(), now: start)
    #expect(first.previousRun == nil)
    let second = run(.granted)
    second.write(MenuState(), now: start.addingTimeInterval(20))
    second.write(MenuState(), now: start.addingTimeInterval(90))
    #expect(second.previousRun?.screenRecording == .denied)
    #expect(second.previousRun?.writtenAt == start)
    #expect(try AppStatusFile.read(in: folder)?.screenRecording == .granted)
}
