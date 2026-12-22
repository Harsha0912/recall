import Foundation
import RecallKit
import RecallTestSupport
import Testing

@testable import RecallApp

@MainActor
struct NewInstallTests {
    private let folder = temporaryFolder("recall-new-install")
    private let old = temporaryFolder("recall-old-location")
    private let service = FakeLoginItemService()

    private func launch(
        _ service: FakeLoginItemService? = nil,
        isTest: Bool = false
    ) -> OnboardingModel {
        let login = LoginItem(service: service ?? self.service)
        NewInstall.prepare(
            AppController(control: RecordingControl(dataDirectory: folder)),
            record: OnboardingRecord.load(from: folder),
            loginItem: login,
            legacyFolder: old,
            isTest: isTest
        )
        return OnboardingModel(
            loginItem: login,
            check: {
                PermissionReport(
                    accessibility: .denied,
                    screenRecording: .denied,
                    microphone: .denied
                )
            },
            ask: { _ in },
            openSettings: { _ in }
        )
    }

    private func clean() {
        for url in [folder, old] { try? FileManager.default.removeItem(at: url) }
    }

    @Test func aNewInstallShowsTheSwitchOnAndStaysPaused() throws {
        defer { clean() }
        #expect(launch().startsAtLogin)
        #expect(service.registerCalls == 1)
        #expect(try RecordingControl(dataDirectory: folder).read().paused)
    }

    @Test func turningItOffLastsWhenMacOSReopensRecallDuringSetup() {
        defer { clean() }
        launch().setStartsAtLogin(false)
        #expect(!launch().startsAtLogin)
        #expect(service.registerCalls == 1)
    }

    @Test func itStaysOnWhenMacOSReopensRecallDuringSetup() {
        defer { clean() }
        _ = launch()
        #expect(launch().startsAtLogin)
        #expect(service.registerCalls == 1)
    }

    @Test(arguments: ["onboarding.json", "control.json", "recall.db", "config.json", "media"])
    func aMacThatAlreadyHasRecallKeepsItOff(_ file: String) throws {
        defer { clean() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not readable".utf8).write(to: folder.appendingPathComponent(file))
        #expect(!launch().startsAtLogin)
        #expect(service.registerCalls == 0)
    }

    @Test func aDataFolderOnAMissingDiskIsNotANewInstall() throws {
        defer { clean() }
        try FileManager.default.createDirectory(
            at: folder.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: folder,
            withDestinationURL: temporaryFolder("recall-missing-disk")
        )
        #expect(!launch().startsAtLogin)
        #expect(service.registerCalls == 0)
    }

    @Test(arguments: ["onboarding.json", "control.json", "recall.db", "config.json", "media"])
    func recallFilesInTheOldLocationKeepItOff(_ file: String) throws {
        defer { clean() }
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data().write(to: old.appendingPathComponent(file))
        #expect(!launch().startsAtLogin)
        #expect(service.registerCalls == 0)
    }

    @Test func anOldLocationOnAMissingDiskKeepsItOff() throws {
        defer { clean() }
        try FileManager.default.createDirectory(
            at: old.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: old,
            withDestinationURL: temporaryFolder("recall-missing-disk")
        )
        #expect(!launch().startsAtLogin)
        #expect(service.registerCalls == 0)
    }

    @Test func anOldLocationThatCannotBeReadKeepsItOff() throws {
        let files = FileManager.default
        try files.createDirectory(at: old, withIntermediateDirectories: true)
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: old.path)
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: old.path)
            clean()
        }
        #expect(!launch().startsAtLogin)
        #expect(service.registerCalls == 0)
    }

    @Test func anotherProjectInAFolderNamedRecallIsStillANewInstall() throws {
        defer { clean() }
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data().write(to: old.appendingPathComponent("notes.txt"))
        #expect(launch().startsAtLogin)
    }

    @Test func aFirstPauseThatCannotBeSavedLeavesTheSettingAlone() throws {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            clean()
        }
        #expect(!launch().startsAtLogin)
        #expect(service.registerCalls == 0)
        let saved = NewInstall.prepare(
            AppController(control: RecordingControl(dataDirectory: folder)),
            record: nil,
            loginItem: LoginItem(service: service),
            legacyFolder: old,
            isTest: true
        )
        #expect(!saved)
    }

    @Test func testCopiesNeverChangeLoginItems() {
        defer { clean() }
        #expect(!launch(isTest: true).startsAtLogin)
        #expect(service.registerCalls == 0)
        #expect(!NewInstall.isTest(environment: [:], marked: false))
        #expect(NewInstall.isTest(environment: [:], marked: true))
        for key in ["RECALL_DATA_DIR", "RECALL_KEYCHAIN_SERVICE", "RECALL_TEST_HOOKS"] {
            #expect(NewInstall.isTest(environment: [key: ""], marked: false))
        }
    }

    @Test func approvalIsExplainedWithoutOpeningSystemSettings() {
        defer { clean() }
        let waiting = FakeLoginItemService(afterRegister: .requiresApproval)
        let model = launch(waiting)
        #expect(model.startsAtLogin)
        #expect(model.loginItemMessage == LoginItem.describe(.requiresApproval))
        #expect(waiting.settingsOpened == 0)
    }

    @Test(arguments: [LoginItemStatus.requiresApproval, .notFound, .enabled])
    func anythingButOffIsLeftAsItIs(_ status: LoginItemStatus) {
        defer { clean() }
        let known = FakeLoginItemService(status: status)
        _ = launch(known)
        #expect(known.registerCalls == 0)
        #expect(known.status() == status)
    }

    @Test func aRefusedDefaultLeavesTheSwitchOff() {
        defer { clean() }
        let refused = FakeLoginItemService(registerError: CocoaError(.fileWriteNoPermission))
        #expect(!launch(refused).startsAtLogin)
    }
}
