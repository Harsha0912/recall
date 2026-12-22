import Testing

@testable import RecallApp

struct MeetingConsentTests {
    private let teams = MeetingEndpoint(app: .teams, pid: 10)
    private let webex = MeetingEndpoint(app: .webex, pid: 20)
    private let zoom = MeetingEndpoint(app: .zoom, pid: 30)

    @Test func missingAndOffPreferencesCannotOfferOrStart() {
        var consent = MeetingConsent()
        for endpoint in [teams, webex, zoom] {
            consent.observe(.possible(endpoint), preferences: [:])
            #expect(consent.prompt == nil)
            consent.accept(endpoint)
            consent.observe(.confirmed(endpoint), preferences: [endpoint.app: .off])
            #expect(consent.prompt == nil)
            #expect(consent.waiting == nil)
            #expect(consent.active == nil)
        }
        consent.observe(.confirmed(teams), preferences: [.teams: .ask])
        #expect(consent.prompt == teams)
    }

    @Test func prejoinAcceptanceWaitsForMatchingConfirmation() {
        for endpoint in [teams, webex] {
            var consent = MeetingConsent()
            let preferences = [endpoint.app: MeetingPreference.ask]
            consent.observe(.possible(endpoint), preferences: preferences)
            #expect(consent.prompt == endpoint)
            consent.accept(endpoint)
            consent.observe(.possible(endpoint), preferences: preferences)
            #expect(consent.prompt == nil)
            #expect(consent.waiting == endpoint)
            #expect(consent.active == nil)
            consent.observe(.confirmed(endpoint), preferences: preferences)
            #expect(consent.waiting == nil)
            #expect(consent.active == endpoint)
            consent.observe(.confirmed(endpoint), preferences: preferences)
            #expect(consent.prompt == nil)
            #expect(consent.active == endpoint)
        }
    }

    @Test func confirmationKeepsOneOfferUntilAnswered() {
        var consent = MeetingConsent()
        for signal in [MeetingSignal.possible(teams), .confirmed(teams), .confirmed(teams)] {
            consent.observe(signal, preferences: [.teams: .ask])
            #expect(consent.prompt == teams)
            #expect(consent.active == nil)
        }
        consent.accept(teams)
        #expect(consent.active == teams)
        #expect(consent.prompt == nil)
        consent.observe(.none, preferences: [.teams: .ask])
        #expect(consent.active == nil)
        consent.observe(.confirmed(teams), preferences: [.teams: .ask])
        #expect(consent.prompt == teams)
        #expect(consent.active == nil)
    }

    @Test func alwaysNeedsContinuousConfirmation() {
        for loss in [MeetingSignal.possible(webex), .uncertain] {
            var consent = MeetingConsent()
            let preferences = [MeetingApp.webex: MeetingPreference.always]
            consent.observe(.possible(webex), preferences: preferences)
            #expect(consent.prompt == nil)
            #expect(consent.active == nil)
            consent.observe(.confirmed(webex), preferences: preferences)
            #expect(consent.active == webex)
            consent.observe(loss, preferences: preferences)
            #expect(consent.active == nil)
            #expect(consent.waiting == nil)
            consent.observe(.confirmed(webex), preferences: preferences)
            #expect(consent.active == nil)
            consent.observe(.none, preferences: preferences)
            consent.observe(.confirmed(webex), preferences: preferences)
            #expect(consent.active == webex)
        }
    }

    @Test func skipSurvivesUncertaintyAndPreferenceChanges() {
        var consent = MeetingConsent()
        consent.observe(.possible(teams), preferences: [.teams: .ask])
        consent.decline(teams)
        consent.accept(teams)
        consent.observe(.uncertain, preferences: [.teams: .ask])
        consent.observe(.confirmed(teams), preferences: [.teams: .ask])
        #expect(consent.prompt == nil)
        consent.observe(.confirmed(teams), preferences: [.teams: .always])
        #expect(consent.active == nil)
        consent.observe(.none, preferences: [:])
        consent.observe(.confirmed(teams), preferences: [.teams: .ask])
        #expect(consent.prompt == teams)
    }

    @Test func aDifferentProcessNeedsItsOwnAnswer() {
        let replacement = MeetingEndpoint(app: .teams, pid: 11)
        var consent = MeetingConsent()
        consent.observe(.possible(teams), preferences: [.teams: .ask])
        consent.accept(teams)
        consent.observe(.confirmed(replacement), preferences: [.teams: .ask])
        consent.accept(teams)
        consent.decline(teams)
        #expect(consent.waiting == nil)
        #expect(consent.active == nil)
        #expect(consent.prompt == replacement)
        consent.accept(replacement)
        #expect(consent.active == replacement)
    }

    @Test func stopCannotBeUndoneByAnotherApp() {
        let preferences = [MeetingApp.teams: MeetingPreference.always, .webex: .ask]
        var consent = MeetingConsent()
        consent.observe(.confirmed(teams), preferences: preferences)
        #expect(consent.active == teams)
        consent.stop()
        #expect(consent.active == nil)
        consent.observe(.confirmed(teams), preferences: preferences)
        #expect(consent.active == nil)
        consent.observe(.confirmed(webex), preferences: preferences)
        #expect(consent.prompt == webex)
        consent.accept(webex)
        #expect(consent.active == webex)
        consent.observe(.confirmed(teams), preferences: preferences)
        #expect(consent.active == nil)
        consent.observe(.none, preferences: preferences)
        consent.observe(.confirmed(teams), preferences: preferences)
        #expect(consent.active == teams)
    }

    @Test func lockInterruptsPromptWaitingAndActiveConsent() {
        for signal in [MeetingSignal.possible(teams), .confirmed(teams)] {
            for accepted in [false, true] {
                var consent = MeetingConsent()
                consent.observe(signal, preferences: [.teams: .ask])
                if accepted { consent.accept(teams) }
                consent.interrupt()
                consent.accept(teams)
                consent.observe(.confirmed(teams), preferences: [.teams: .ask])
                #expect(consent.prompt == nil)
                #expect(consent.waiting == nil)
                #expect(consent.active == nil)
            }
        }
    }

    @Test func prejoinPreferenceChangesCannotRepeatAnOffer() {
        var consent = MeetingConsent()
        consent.observe(.possible(teams), preferences: [.teams: .ask])
        #expect(consent.prompt == teams)
        consent.observe(.possible(teams), preferences: [.teams: .always])
        #expect(consent.prompt == nil)
        #expect(consent.waiting == teams)
        #expect(consent.active == nil)
        consent.observe(.possible(teams), preferences: [.teams: .ask])
        consent.accept(teams)
        consent.observe(.confirmed(teams), preferences: [.teams: .ask])
        #expect(consent.prompt == nil)
        #expect(consent.waiting == nil)
        #expect(consent.active == nil)
    }

    @Test func lossOfConfirmationInvalidatesAnUnansweredPrompt() {
        var consent = MeetingConsent()
        consent.observe(.confirmed(teams), preferences: [.teams: .ask])
        #expect(consent.prompt == teams)
        consent.observe(.possible(teams), preferences: [.teams: .ask])
        #expect(consent.prompt == nil)
        #expect(consent.isSuppressed(teams))
        consent.accept(teams)
        consent.observe(.possible(teams), preferences: [.teams: .ask])
        #expect(consent.prompt == nil)
        consent.observe(.confirmed(teams), preferences: [.teams: .ask])
        #expect(consent.prompt == teams)
        #expect(!consent.isSuppressed(teams))
        #expect(consent.waiting == nil)
        #expect(consent.active == nil)
    }

    @Test func disablingRevokesPendingAndActivePermission() {
        var consent = MeetingConsent()
        consent.observe(.possible(teams), preferences: [.teams: .ask])
        consent.observe(.possible(teams), preferences: [:])
        consent.accept(teams)
        #expect(consent.prompt == nil)
        #expect(consent.waiting == nil)
        consent.observe(.confirmed(webex), preferences: [.webex: .always])
        #expect(consent.active == webex)
        consent.observe(.confirmed(webex), preferences: [.webex: .ask])
        #expect(consent.active == nil)
        #expect(consent.prompt == nil)
        consent.observe(.confirmed(webex), preferences: [.webex: .always])
        #expect(consent.active == nil)
    }

    @Test func zoomNeedsExplicitAcceptanceForEachNotesRange() {
        var consent = MeetingConsent()
        consent.observe(.possible(zoom), preferences: [.zoom: .always])
        #expect(consent.prompt == nil)
        #expect(consent.waiting == nil)
        #expect(consent.active == nil)
        consent.observe(.confirmed(zoom), preferences: [.zoom: .always])
        #expect(consent.active == nil)
        consent.observe(.possible(zoom), preferences: [.zoom: .ask])
        #expect(consent.prompt == zoom)
        #expect(consent.active == nil)
        consent.accept(zoom)
        #expect(consent.active == zoom)
        consent.observe(.possible(zoom), preferences: [.zoom: .ask])
        #expect(consent.prompt == nil)
        #expect(consent.active == zoom)
        consent.observe(.uncertain, preferences: [.zoom: .ask])
        #expect(consent.active == nil)
        consent.observe(.possible(zoom), preferences: [.zoom: .ask])
        #expect(consent.prompt == nil)
        consent.observe(.none, preferences: [:])
        consent.observe(.possible(zoom), preferences: [.zoom: .ask])
        #expect(consent.prompt == zoom)
    }
}
