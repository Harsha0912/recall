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
    .timeLimit(.minutes(1))
)
func backupScreensDrawOffscreen() async throws {
    let folder = URL(
        fileURLWithPath: try #require(ProcessInfo.processInfo.environment["RECALL_BACKUP_PICTURE"])
    )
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

    let setupModel = FullBackupSetup(
        code: code,
        signIn: {},
        turnOn: { _ in },
        copyCode: { _ in true }
    )
    func drawSetup(_ name: String) async throws {
        try await draw(name, nil, FullBackupSetupView(model: setupModel, onClose: {}))
    }
    try await drawSetup("1-intro")
    await setupModel.start()
    try await drawSetup("2-code")
    setupModel.savedCode()
    setupModel.typed = "wrong"
    await setupModel.confirm()
    try await drawSetup("3-check-wrong")
    setupModel.typed = code.text
    await setupModel.confirm()
    try await drawSetup("4-on")

    let choices = [
        BackupChoice(id: UUID(), madeAt: day, bytes: 4_200_000_000),
        BackupChoice(id: UUID(), madeAt: day.addingTimeInterval(-90_000), bytes: 900_000_000),
    ]
    let restore = FullRestoreModel(
        signIn: {},
        restore: { _, _ in
            throw HistoryBackupError.severalHistories(choices, unreadable: 0)
        },
        keepBackingUp: { _ in }
    )
    func drawRestore(_ name: String) async throws {
        try await draw(name, nil, FullRestoreView(model: restore, onClose: {}))
    }
    try await drawRestore("5-restore-intro")
    await restore.start()
    try await drawRestore("6-restore-code")
    restore.typed = code.text
    await restore.useCode()
    try await drawRestore("7-restore-choose")

    var off = MenuState()
    off.isDatabaseOpen = true
    off.lastTick = .recording
    off.googleDrive = GoogleDriveStatus(isOn: false)
    var states = [("0-settings-before", off)]
    off.fullBackup = FullBackupStatus()
    states.append(("8-settings-off", off))
    var on = off
    on.googleDrive = GoogleDriveStatus(isOn: true)
    var status = FullBackupStatus()
    status.isOn = true
    status.turnedOnAt = day
    status.lastFinishedAt = day
    on.fullBackup = status
    states.append(("9-settings-on", on))
    status.isStale = true
    status.driveIsNearlyFull = true
    status.problem = "Your Google Drive is full."
    on.fullBackup = status
    states.append(("10-settings-stopped", on))
    for (name, state) in states {
        let model = SettingsModel(
            login: LoginItem(service: FakeLoginItemService(afterRegister: .enabled)),
            dataDirectory: folder.appendingPathComponent("data-\(name)"),
            usage: { nil },
            handle: { _ in }
        )
        model.present(.storage, state: state)
        try await draw(name, NSSize(width: 820, height: 720), SettingsView(model: model))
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
    for (name, offers) in [("0-first-run-before", false), ("11-first-run", true)] {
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
