import AppKit
import OSLog
import RecallCore
import RecallStorage
import Testing
import os

@testable import RecallApp
@testable import RecallKit

private struct NoSpace: Error {}

@MainActor
@Suite struct UpdateWayBackKeeperTests {
    @Test func waitsForTheCopyAndThenLetsTheUpdateGo() async {
        let saves = OSAllocatedUnfairLock(initialState: 0)
        let keeper = UpdateWayBackKeeper { _ in
            saves.withLock { $0 += 1 }
            return Data([1])
        }
        await withCheckedContinuation { done in
            keeper.changed = { done.resume() }
            #expect(keeper.wait(hadLibrary: true) == .savingWayBack)
            #expect(keeper.wait(hadLibrary: true) == .savingWayBack)
        }
        #expect(keeper.wait(hadLibrary: true) == nil)
        #expect(keeper.code == Data([1]))
        #expect(saves.withLock { $0 } == 1)
    }

    @Test func aFailedCopyHoldsTheUpdateAndTriesAgainAfterAMinute() async {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let full = OSAllocatedUnfairLock(initialState: true)
        let keeper = UpdateWayBackKeeper(clock: { now }) { _ in
            if full.withLock({ $0 }) { throw NoSpace() }
            return Data([1])
        }
        await withCheckedContinuation { done in
            keeper.changed = { done.resume() }
            _ = keeper.wait(hadLibrary: true)
        }
        #expect(keeper.wait(hadLibrary: true) == .noWayBack)
        full.withLock { $0 = false }
        now += 61
        await withCheckedContinuation { done in
            keeper.changed = { done.resume() }
            #expect(keeper.wait(hadLibrary: true) == .savingWayBack)
        }
        #expect(keeper.wait(hadLibrary: true) == nil)
    }

    @Test func aCopyThatIsGoneIsMadeAgain() async {
        var kept = true
        let keeper = UpdateWayBackKeeper(stillKept: { kept }) { _ in Data([1]) }
        await withCheckedContinuation { done in
            keeper.changed = { done.resume() }
            _ = keeper.wait(hadLibrary: true)
        }
        #expect(keeper.wait(hadLibrary: true) == nil)
        kept = false
        keeper.changed = {}
        #expect(keeper.wait(hadLibrary: true) == .savingWayBack)
    }

    @Test func aKeychainFailureIsToldApartFromABrokenLibrary() {
        var state = MenuState()
        state.openFailure = "\(StorageError.keychain(status: -128))"
        #expect(state.keychainBlocked)
        state.openFailure = "\(StorageError.lockWaitTimedOut(path: "x", seconds: 5))"
        #expect(state.keychainBlocked)
        state.openFailure = "\(StorageError.wrongKey)"
        #expect(!state.keychainBlocked)
        state.openFailure = nil
        #expect(!state.keychainBlocked)
    }

    @Test func theAppReportsWhatTheGuardNeedsToKnow() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let writer = AppStatusWriter(
            dataDirectory: folder,
            logger: Logger(),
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
        state.openFailure = "\(StorageError.keychain(status: -128))"
        writer.write(state)
        let denied = try #require(try AppStatusFile.read(in: folder))
        #expect(denied.keychainBlocked == true)
        #expect(denied.databaseOpen == false)
        #expect(denied.holdsUnsavedChoice == nil)

        state.initialPauseUnconfirmed = true
        writer.write(state)
        #expect(try AppStatusFile.read(in: folder)?.holdsUnsavedChoice == true)

        state.openFailure = nil
        state.initialPauseUnconfirmed = false
        state.isDatabaseOpen = true
        writer.write(state)
        let open = try #require(try AppStatusFile.read(in: folder))
        #expect(open.keychainBlocked == nil)
        #expect(open.databaseOpen == true)

        state.control.paused = true
        state.isPausing = true
        state.stillClosing = ["Audio"]
        writer.write(state)
        let closing = try #require(UpdateReportedStatus.read(in: folder))
        #expect(closing.databaseOpen && !closing.failed && !closing.holdsUnsavedChoice)

        state.control.paused = false
        state.isPausing = false
        state.stillClosing = []
        state.lastTick = .failed("the screen can’t be read")
        writer.write(state)
        let failing = try #require(UpdateReportedStatus.read(in: folder))
        #expect(failing.databaseOpen && failing.failed)
    }

    @Test(arguments: [true, false], [true, false])
    func aPauseThatCannotBeSavedReachesTheGuard(fromTheApp: Bool, reports: Bool) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let control = RecordingControl(dataDirectory: folder)
        try control.update { $0.paused = false }
        let observation = control.observe(every: 600) { _ in }
        func allowSaving(_ allowed: Bool) throws {
            if reports {
                try FileManager.default.setAttributes(
                    [.immutable: !allowed],
                    ofItemAtPath: control.fileURL.path
                )
            } else {
                try FileManager.default.setAttributes(
                    [.posixPermissions: allowed ? 0o700 : 0o500],
                    ofItemAtPath: folder.path
                )
            }
        }
        defer {
            observation.cancel()
            try? allowSaving(true)
            try? FileManager.default.removeItem(at: folder)
        }
        let writer = AppStatusWriter(
            dataDirectory: folder,
            logger: Logger(),
            readPermissions: {
                PermissionReport(
                    accessibility: .granted,
                    screenRecording: .granted,
                    microphone: .granted
                )
            },
            readLoginItem: { .disabled }
        )
        let controller = AppController(control: control)
        controller.onChange = { writer.write($0) }
        let guardian = UnsavedPauseSignal(dataDirectory: folder)
        controller.update { $0.isDatabaseOpen = true }
        #expect(!guardian.isOn)

        try allowSaving(false)
        #expect(throws: RecordingControlError.self) {
            if fromTheApp {
                try controller.perform(.pause)
            } else {
                try control.update { $0.paused = true }
            }
        }
        if !fromTheApp { controller.controlChanged(control.currentOrPaused()) }
        #expect(guardian.isOn)
        #expect(UpdateReportedStatus.read(in: folder)?.holdsUnsavedChoice == reports)

        try controller.perform(.resume)
        #expect(!guardian.isOn)
        #expect(UpdateReportedStatus.read(in: folder)?.holdsUnsavedChoice == false)
    }

    @Test func aSavedPauseOrAMissingAnswerIsNotAnUnsavedPause() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let writer = AppStatusWriter(
            dataDirectory: folder,
            logger: Logger(),
            readPermissions: {
                PermissionReport(
                    accessibility: .granted,
                    screenRecording: .granted,
                    microphone: .granted
                )
            },
            readLoginItem: { .disabled }
        )
        for control in [RecordingState(paused: true), .notSaved, RecordingState()] {
            var state = MenuState()
            state.isDatabaseOpen = true
            state.control = control
            writer.write(state)
            #expect(UpdateReportedStatus.read(in: folder)?.holdsUnsavedChoice == false)
            #expect(!UnsavedPauseSignal(dataDirectory: folder).isOn)
        }
    }

    @Test func quittingEndsTheWatchOnlyWhenTheVersionDidNotFail() throws {
        for (failure, ends) in [
            (nil, true),
            ("\(StorageError.keychain(status: -128))", true),
            ("\(StorageError.wrongKey)", false),
        ] as [(String?, Bool)] {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let bundle = folder.appendingPathComponent("Recall.app")
            let contents = bundle.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(
                at: contents,
                withIntermediateDirectories: true
            )
            try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleVersion": "1.0.0", "RecallSchemaVersion": 10],
                format: .xml,
                options: 0
            ).write(to: contents.appendingPathComponent("Info.plist"))
            let store = UpdateWayBack(
                dataDirectory: folder,
                seal: { _ in Data("seal".utf8) },
                clone: { try FileManager.default.copyItem(at: $0, to: $1) }
            )
            try store.prepare(bundle: bundle, owner: 10, hadLibrary: true, now: Date())
            let center = NotificationCenter()
            var state = MenuState()
            state.openFailure = failure
            let watch = UpdateWayBackKeeper.endWatchOnQuit(store, center: center, pid: 11) {
                state
            }
            defer { center.removeObserver(watch) }
            #expect((try? store.record()) != nil)
            center.post(name: NSApplication.willTerminateNotification, object: nil)
            #expect(((try? store.record()) == nil) == ends)
        }
    }
}
