import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

struct FirstSearchCheckTests {
    private var recording: MenuState {
        var state = MenuState()
        state.isDatabaseOpen = true
        state.lastTick = .recording
        state.momentCount = 0
        state.sourceLines = ["Screen text: recording, 0 moments"]
        return state
    }

    @Test func aFreshLibraryOffersALocalExampleWithoutAClient() throws {
        let check = FirstSearchCheck(recording)
        #expect(check.search == MenuButton(title: "Search Recall…", action: .openSearchPage))
        #expect(check.local.contains("without AI"))
        #expect(check.local.contains("different harmless word"))
        #expect(check.local.contains("blank TextEdit document"))
        #expect(check.local.contains("hide TextEdit"))
        #expect(check.local.contains("first word only"))
        let client = try #require(check.client)
        #expect(client.contains("After a match"))
        #expect(client.contains("Hidden from AI"))
        #expect(client.contains("may send results to its provider"))
        #expect(client.contains("give only the first word"))
        #expect(client.contains("one TextEdit screen hit"))
        #expect(client.contains("last 5 minutes using keyword search"))
        #expect(client.contains("Stop if filters are missing"))
        #expect(client.contains("second word, TextEdit and the time"))
        #expect(client.contains("Ignore hits from this guide or the chat"))
    }

    @Test func pauseAndMissingPermissionKeepSavedHistorySearchable() {
        var state = recording
        state.lastTick = .needsPermission
        let denied = FirstSearchCheck(state)
        #expect(denied.local.contains("Settings → Permissions"))
        state.control.paused = true
        let paused = FirstSearchCheck(state)
        #expect(paused.local.contains("Recording is paused"))
        state.control.paused = false
        state.lastTick = .failed("private failure")
        let failed = FirstSearchCheck(state)
        #expect(failed.local.contains("Settings → Status"))
        #expect(!failed.local.contains("private failure"))
        for check in [denied, paused, failed] {
            #expect(check.search?.action == .openSearchPage)
            #expect(check.local.contains("saved history"))
            #expect(check.client == nil)
        }
    }

    @Test func aRecordingTickAloneCannotConfirmScreenText() {
        var state = recording
        state.momentCount = 12
        state.control.screenAway = true
        #expect(FirstSearchCheck(state).client == nil)
        state.control.screenAway = false
        for line in [
            "paused", "needs Accessibility permission", "failed to start", "error: private",
        ] {
            state.sourceLines = ["Screen text: " + line]
            let check = FirstSearchCheck(state)
            #expect(check.search?.action == .openSearchPage)
            #expect(!check.local.contains("TextEdit"))
            #expect(check.client == nil)
        }
        state.sourceLines = []
        #expect(FirstSearchCheck(state).client == nil)
        state.control.visualRecordEnabled = false
        state.sourceLines = [
            "Screen text: recording, 12 moments", "Audio: mic needs Microphone permission",
        ]
        #expect(FirstSearchCheck(state).client != nil)
    }

    @Test func unavailableHistoryDoesNotOfferASearchOrRetry() {
        var state = MenuState()
        #expect(FirstSearchCheck(state).search == nil)
        state = recording
        state.openFailure = "private failure"
        let failed = FirstSearchCheck(state)
        #expect(failed.search == nil)
        #expect(failed.client == nil)
        #expect(failed.local == "History unavailable. " + MenuState.preserveHistory)
        #expect(!failed.local.contains("Settings → Status"))
        #expect(!failed.local.contains("private failure"))
        #expect(!failed.local.contains("Retry"))
        state.openFailure = nil
        state.isAway = true
        #expect(FirstSearchCheck(state).search == nil)
        state.isAway = false
        state.isAsleep = true
        #expect(FirstSearchCheck(state).search == nil)
    }

    @MainActor @Test func missingDatabaseGuidanceProtectsHistoryAcrossAllThreeSurfaces() throws {
        var state = recording
        state.markDatabaseLost()
        let panel = SearchPanelModel()
        panel.update(state, search: nil)
        let search = try #require(panel.historyUnavailable)
        let check = FirstSearchCheck(state)
        let diagnostics = SettingsSection.diagnostics.entries(for: state)
        #expect(diagnostics.contains(.info("Error: " + MenuState.databaseChanged)))
        #expect(MenuState.databaseChanged.contains("deleted or replaced"))
        for message in [check.local, search, MenuState.databaseChanged] {
            #expect(message.contains("can create an empty one"))
            #expect(message.contains("Quit Recall and connected apps"))
            #expect(message.contains("copy of the whole folder"))
            #expect(!message.contains("Retry"))
            #expect(!message.contains("Settings → Status"))
        }
        #expect(!diagnostics.contains(.info("Screen text: recording, 0 moments")))
        state = MenuState()
        state.openFailure = "private error"
        state.initialPauseUnconfirmed = true
        panel.update(state, search: nil)
        #expect(FirstSearchCheck(state).local.contains("first pause"))
        #expect(panel.historyUnavailable?.hasSuffix("Then choose Retry.") == true)
        #expect(FirstSearchCheck(state).local.hasSuffix("Then choose Retry."))
        state.openFailure = nil
        panel.update(state, search: nil)
        #expect(panel.historyUnavailable == nil)
    }

    @MainActor private func makeController() -> AppController {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString
        )
        return AppController(control: RecordingControl(dataDirectory: folder))
    }

    @MainActor @Test func losingTheDatabaseReplacesRetryAndRejectsStaleActions() {
        let controller = makeController()
        controller.update { $0 = recording }
        controller.update { $0.markDatabaseLost() }
        let lost = controller.state
        let buttons = MenuModel.entries(for: lost).compactMap { entry -> MenuButton? in
            if case .button(let item) = entry { return item }
            return nil
        }
        let recovery = buttons.first { $0.title == "Review Recovery Steps…" }
        #expect(recovery?.action == .settings(.diagnostics))
        #expect(recovery?.isEnabled == true)
        #expect(!buttons.contains { $0.action == .retry })
        controller.retryStartup { Issue.record("A stale Retry must not start a new database") }
        #expect(controller.state == lost)
        #expect(!controller.state.isDatabaseOpen)
        #expect(FirstSearchCheck(controller.state).search == nil)
    }

    @MainActor @Test func startupAndFirstPauseFailuresCanStillRetryOnce() {
        for pause in [false, true] {
            let controller = makeController()
            controller.update {
                $0.openFailure = "synthetic startup failure"
                $0.initialPauseUnconfirmed = pause
            }
            #expect(controller.state.menuWarning?.action == .retry)
            var starts = 0
            controller.retryStartup { starts += 1 }
            controller.retryStartup { starts += 1 }
            #expect(starts == 1)
            #expect(controller.state.openFailure == nil)
        }
    }

    @MainActor @Test func aStartThatCanClearIsTriedAgainWithoutAClick() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-startup-retry-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let failed = Date(timeIntervalSince1970: 1_800_000_000)
        let due = failed.addingTimeInterval(StartupRecovery.interval)
        var recovery = StartupRecovery(dataDirectory: folder)
        recovery.failed(StorageError.sqlite(code: 10, message: "disk I/O error"), at: failed)
        let controller = makeController()
        var starts = 0

        controller.retryStartupIfDue(recovery, now: due) { starts += 1 }
        #expect(starts == 0)
        controller.update { $0.openFailure = "disk I/O error" }
        controller.retryStartupIfDue(nil, now: due) { starts += 1 }
        controller.retryStartupIfDue(recovery, now: failed) { starts += 1 }
        #expect(starts == 0)
        controller.retryStartupIfDue(recovery, now: due) { starts += 1 }
        #expect(starts == 1)
        #expect(controller.state.openFailure == "disk I/O error")

        controller.retryStartup(after: recovery) { starts += 1 }
        #expect(starts == 2)
        let lost = makeController()
        lost.update { $0.markDatabaseLost() }
        lost.retryStartupIfDue(recovery, now: due) { starts += 1 }
        lost.retryStartup(after: recovery) { starts += 1 }
        #expect(starts == 2)

        controller.update { $0.openFailure = "moved" }
        try FileManager.default.removeItem(at: folder)
        controller.retryStartup(after: recovery) { starts += 1 }
        controller.retryStartup(after: nil) { starts += 1 }
        #expect(starts == 2)
        #expect(controller.state.canRetryStartup)
    }

    @Test func sessionVerificationStillRequiresCheckingAnAnswer() {
        for app in AIApp.allCases {
            #expect(app.guidance(for: .registered).contains(app.restart))
            #expect(app.guidance(for: .connected).contains("session only"))
            #expect(app.guidance(for: .connected).contains(FirstSearchCheck.location))
            #expect(!app.guidance(for: .unavailable).contains(FirstSearchCheck.location))
        }
    }
}
