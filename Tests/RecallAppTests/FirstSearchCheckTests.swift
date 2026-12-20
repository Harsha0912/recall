import RecallCore
import RecallKit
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
        #expect(check.local.contains("hide TextEdit"))
        #expect(check.local.contains("first word only"))
        let client = try #require(check.client)
        #expect(client.contains("After a match"))
        #expect(client.contains("Hidden Apps"))
        #expect(client.contains("may send results to its provider"))
        #expect(client.contains("give only the first word"))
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
        #expect(failed.local.contains("Settings → Diagnostics"))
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
        #expect(failed.local.contains("Leave the data folder unchanged"))
        #expect(failed.local.contains("Settings → Diagnostics"))
        #expect(!failed.local.contains("Retry"))
        #expect(!failed.local.contains("private failure"))
        state.openFailure = nil
        state.isAway = true
        #expect(FirstSearchCheck(state).search == nil)
        state.isAway = false
        state.isAsleep = true
        #expect(FirstSearchCheck(state).search == nil)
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
