import AppKit
import Foundation
import RecallKit
import RecallTestSupport
import SwiftUI
import Testing

@testable import RecallApp
@testable import RecallStorage

@MainActor
@Test(
    .enabled(if: ProcessInfo.processInfo.environment["RECALL_BACKUP_PICTURE"] != nil),
    .timeLimit(.minutes(3))
)
func backupScreensDrawOffscreen() async throws {
    let folder = URL(
        fileURLWithPath: try #require(ProcessInfo.processInfo.environment["RECALL_BACKUP_PICTURE"])
    )
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let day = Date(timeIntervalSince1970: 1_800_000_000)
    let code = RecoveryCode()

    func draw(_ name: String, _ size: NSSize? = nil, _ view: some View) async throws {
        for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let host = NSHostingView(
                rootView: AnyView(
                    view.frame(width: size?.width, height: size?.height)
                        .background(Color(nsColor: .windowBackgroundColor))
                )
            )
            host.appearance = NSAppearance(named: appearance)
            host.frame = NSRect(origin: .zero, size: size ?? host.fittingSize)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: folder.appendingPathComponent("\(name)-\(look).png"))
        }
    }

    func hang() async throws { try await Task.sleep(for: .seconds(600)) }
    func drawWhile(
        _ work: @escaping @MainActor () async -> Void,
        _ picture: () async throws -> Void
    ) async throws {
        let running = Task { await work() }
        try await Task.sleep(for: .milliseconds(100))
        try await picture()
        running.cancel()
        await running.value
    }

    func drawSetup(_ name: String, _ model: FullBackupSetup) async throws {
        try await draw(name, nil, FullBackupSetupView(model: model, onClose: {}))
    }
    let connecting = FullBackupSetup(
        code: code,
        signIn: hang,
        turnOn: { _ in },
        copyCode: { _ in true }
    )
    try await drawWhile({ await connecting.connect() }) {
        try await drawSetup("1-connecting", connecting)
    }
    try await drawSetup("2-not-connected", connecting)
    let setup = FullBackupSetup(
        code: code,
        hasOlderBackup: true,
        signIn: {},
        turnOn: { _ in try await hang() },
        copyCode: { _ in true }
    )
    await setup.connect()
    try await drawSetup("3-code", setup)
    setup.copy()
    try await drawSetup("4-code-copied", setup)
    setup.typed = code.text.hasSuffix("2222") ? "3333" : "2222"
    await setup.check()
    try await drawSetup("5-code-wrong", setup)
    setup.typed = String(code.text.suffix(4))
    try await drawWhile({ await setup.check() }) { try await drawSetup("6-starting", setup) }
    try await drawSetup("7-not-started", setup)
    let finished = FullBackupSetup(
        code: code,
        signIn: {},
        turnOn: { _ in },
        copyCode: { _ in true }
    )
    await finished.connect()
    finished.typed = code.text
    await finished.check()
    try await drawSetup("8-started", finished)

    let choices = [
        BackupChoice(id: UUID(), madeAt: day, bytes: 4_200_000_000),
        BackupChoice(id: UUID(), madeAt: day.addingTimeInterval(-90_000), bytes: 900_000_000),
    ]
    func drawRestore(_ name: String, _ model: FullRestoreModel) async throws {
        try await draw(name, nil, FullRestoreView(model: model, onClose: {}))
    }
    func restore(
        signIn: @escaping () async throws -> Void = {},
        notPlaying: Int? = 0,
        settings: RestoreSettings = RestoreSettings(),
        keepBackingUp: @escaping (RecoveryCode) async throws -> Void = { _ in },
        _ result: @escaping (UUID?) async throws -> RestoredHistory
    ) -> FullRestoreModel {
        FullRestoreModel(
            signIn: signIn,
            restore: { _, choice in try await result(choice) },
            countNotPlaying: { notPlaying },
            keepBackingUp: keepBackingUp,
            settings: { settings }
        )
    }
    let whole = RestoredHistory(madeAt: day, bytes: 1)
    let waiting = restore(signIn: hang) { _ in whole }
    try await drawWhile({ await waiting.connect() }) {
        try await drawRestore("20-restore-connecting", waiting)
    }
    try await drawRestore("21-restore-not-connected", waiting)
    let slow = restore { _ in
        try await hang()
        return whole
    }
    await slow.connect()
    try await drawRestore("22-restore-code", slow)
    slow.typed = "wrong"
    await slow.useCode()
    try await drawRestore("23-restore-code-wrong", slow)
    slow.typed = code.text
    try await drawWhile({ await slow.useCode() }) {
        try await drawRestore("24-restoring", slow)
    }
    let several = restore { choice in
        guard choice != nil else {
            throw HistoryBackupError.severalHistories(choices, unreadable: 1)
        }
        return whole
    }
    await several.connect()
    several.typed = code.text
    await several.useCode()
    try await drawRestore("25-restore-choose", several)
    for (name, missing) in [("all", 0), ("some", 12), ("unknown", nil)] as [(String, Int?)] {
        let model = restore(notPlaying: missing) { _ in whole }
        await model.connect()
        model.typed = code.text
        await model.useCode()
        try await drawRestore("26-restored-\(name)-play", model)
        if missing == 0 {
            await model.backUp()
            try await drawRestore("27-restored-and-backing-up", model)
        }
    }
    let unlocked = restore(settings: RestoreSettings(hasBackup: true, isBackupOn: true)) { _ in
        RestoredHistory(madeAt: nil, bytes: 1)
    }
    await unlocked.connect()
    unlocked.typed = code.text
    await unlocked.useCode()
    try await drawRestore("28-unlocked", unlocked)

    func settings(_ change: (inout FullBackupStatus) -> Void = { _ in }) -> MenuState {
        var state = MenuState()
        state.isDatabaseOpen = true
        state.lastTick = .recording
        state.googleDrive = GoogleDriveStatus(isOn: false)
        var status = FullBackupStatus()
        status.isOn = true
        status.turnedOnAt = day
        status.lastFinishedAt = day
        status.facts.clipsWithoutWords = 0
        status.completeThrough = day
        status.recordings = RecordingsCount()
        change(&status)
        state.fullBackup = status
        return state
    }
    var before = settings()
    before.fullBackup = nil
    var archive = settings()
    archive.googleDrive = GoogleDriveStatus(isOn: true)
    let states: [(String, MenuState)] = [
        ("0-settings-before", before),
        ("40-settings-off", settings { $0 = FullBackupStatus() }),
        ("41-settings-on", settings()),
        (
            "42-settings-first-backup",
            settings { status in
                status.lastFinishedAt = nil
                status.completeThrough = nil
                status.isRunning = true
                status.facts.clipsWithoutWords = 3
                status.recordings = RecordingsCount(waiting: 2_900)
            }
        ),
        ("43-settings-drive-full", settings { $0.stop = .driveFull }),
        ("44-settings-signed-out", settings { $0.needsSignIn = true }),
        ("45-settings-no-connection", settings { $0.stop = .noConnection }),
        ("46-settings-other-account", settings { $0.stop = .otherAccount }),
        (
            "47-settings-recordings-full",
            settings { status in
                status.recordingsStop = .driveFull
                status.recordingsProblem =
                    FullBackupError.driveNearlyFull(needed: 9_000_000_000, free: 2_000_000_000)
                    .description
                status.recordings = RecordingsCount(waiting: 120)
            }
        ),
        (
            "48-settings-missing",
            settings { status in
                status.lastFinishedAt = nil
                status.completeThrough = nil
                status.isMissing = true
            }
        ),
        (
            "49-settings-delete-not-sent",
            settings { status in
                status.facts.deletes = .notSent
                status.deletionProblem = "Recall could not reach Google Drive."
                status.deletionIsRetried = true
            }
        ),
        (
            "50-settings-old-mac-needed",
            settings { status in
                status.facts.hasOldMacsBackup = true
                status.completeThrough = nil
                status.recordings = RecordingsCount(waiting: 412)
            }
        ),
        ("50-settings-old-mac-can-go", settings { $0.facts.hasOldMacsBackup = true }),
        (
            "50-settings-old-mac-backup-off",
            settings { status in
                status = FullBackupStatus()
                status.facts.hasOldMacsBackup = true
            }
        ),
        ("50-settings-recordings-missing", settings { $0.recordings = .init(missing: 12) }),
        ("50-settings-older-backup", settings { $0.olderBackups = 1 }),
        ("50-settings-delete-not-noted", settings { $0.facts.deletes = .notRecorded }),
        (
            "51-settings-turning-off",
            settings { status in
                status.isOn = false
                status.isTurningOff = true
            }
        ),
        (
            "52-settings-unreadable",
            settings { status in
                status = FullBackupStatus()
                status.isUnreadable = true
            }
        ),
        ("53-settings-old-archive", archive),
    ]
    for (name, state) in states {
        let model = SettingsModel(
            login: LoginItem(service: FakeLoginItemService(afterRegister: .enabled)),
            dataDirectory: folder.appendingPathComponent("data-\(name)"),
            usage: { nil },
            handle: { _ in }
        )
        model.present(.storage, state: state)
        try await draw(name, NSSize(width: 820, height: 900), SettingsView(model: model))
    }

    let onboarding = OnboardingModel(
        loginItem: LoginItem(service: FakeLoginItemService(afterRegister: .enabled)),
        check: {
            PermissionReport(
                accessibility: .notAsked,
                screenRecording: .notAsked,
                microphone: .notAsked
            )
        },
        ask: { _ in },
        openSettings: { _ in }
    )
    for (name, offers) in [("0-first-run-before", false), ("60-first-run", true)] {
        try await draw(
            name,
            nil,
            OnboardingView(
                model: onboarding,
                claudeCommand: nil,
                onRestore: offers ? {} : nil,
                runConnect: { _ in .failed(1) },
                onSkip: {},
                onFinish: {}
            )
        )
    }
}
