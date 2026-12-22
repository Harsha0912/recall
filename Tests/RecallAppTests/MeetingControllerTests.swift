import Foundation
import Testing

@testable import RecallApp

@MainActor
struct MeetingControllerTests {
    private let teams = MeetingEndpoint(app: .teams, pid: 12)
    private let zoom = MeetingEndpoint(app: .zoom, pid: 14)
    private let webex = MeetingEndpoint(app: .webex, pid: 16)

    @MainActor
    private final class Fixture {
        let origin = ContinuousClock.Instant.now
        let start = Date(timeIntervalSince1970: 10_000)
        var second = 0
        var available = true
        var mic = true
        var offset = Duration.zero
        var granted = true
        var events = [String]()
        var saved = [String]()
        var initial: [MeetingApp: MeetingPreference]
        lazy var controller = MeetingController(
            preferences: initial,
            eligible: { [unowned self] in available },
            micAvailable: { [unowned self] in mic },
            save: { [unowned self] app, preference in
                saved.append(app.rawValue + "-" + preference.rawValue)
            },
            renew: { [unowned self] endpoint, continuing in
                events.append(endpoint.app.rawValue + (continuing ? " keep" : " start"))
                return granted
            },
            endAudio: { [unowned self] in events.append("end") },
            now: { [unowned self] in start.addingTimeInterval(Double(second)) },
            clock: { [unowned self] in origin.advanced(by: .seconds(second) + offset) },
            schedulesChecks: false
        )

        init(_ preferences: [MeetingApp: MeetingPreference] = [.teams: .ask]) {
            initial = preferences
        }

        func see(_ signal: MeetingSignal, after offset: Int = 1) throws {
            second += offset
            let check = try #require(controller.beginCheck())
            controller.complete(check, signal: signal)
        }
    }

    @Test func detectionDoesNotRunByDefaultOrGrantAlwaysToZoom() {
        let fixture = Fixture([:])
        let controller = fixture.controller
        #expect(controller.beginCheck() == nil)
        controller.set(.always, for: .zoom)
        #expect(controller.beginCheck() == nil)
        #expect(fixture.saved.isEmpty)
        controller.set(.ask, for: .teams)
        controller.set(.ask, for: .teams)
        #expect(fixture.saved == ["teams-ask"])
        #expect(controller.beginCheck()?.enabled == [.teams])
        #expect(fixture.events.isEmpty)
    }

    @Test func prejoinNeedsAFreshConfirmationAndReviewEndsAtLastGoodSample() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.possible(teams))
        let offer = try #require(controller.status.offer)
        let stale = try #require(controller.beginCheck())
        controller.respond(to: offer, accept: true)
        controller.complete(stale, signal: .confirmed(teams))
        #expect(controller.status.waiting == teams)
        #expect(fixture.events.isEmpty)
        try fixture.see(.possible(teams))
        #expect(fixture.events.isEmpty)
        try fixture.see(.confirmed(teams))
        #expect(controller.status.active == teams)
        try fixture.see(.confirmed(teams))
        try fixture.see(.uncertain)
        #expect(controller.status.active == nil)
        let review = try #require(controller.status.previous)
        #expect(review.app == .teams)
        #expect(review.start == fixture.start.addingTimeInterval(3))
        #expect(review.end == fixture.start.addingTimeInterval(4))
        try fixture.see(.confirmed(teams))
        #expect(fixture.events == ["teams start", "teams keep", "end"])
        #expect(controller.status.active == nil)
        #expect(controller.status.offer != nil)
        controller.suspend(forget: true)
        #expect(controller.status.previous == nil)
    }

    @Test func staleCardCannotStartAnotherCallEvenWhenTheAppReusesItsProcess() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.confirmed(teams))
        let old = try #require(controller.status.offer)
        try fixture.see(.none)
        try fixture.see(.confirmed(teams))
        let new = try #require(controller.status.offer)
        #expect(new != old)
        controller.respond(to: old, accept: true)
        #expect(controller.status.offer == new)
        controller.respond(to: new, accept: false)
        try fixture.see(.confirmed(teams))
        #expect(fixture.events.isEmpty)
        #expect(controller.status.offer == nil)
        #expect(fixture.saved.isEmpty)
    }

    @Test func staleResultsAndQueuedChecksCannotSurviveSuspensionOrQuit() throws {
        let fixture = Fixture([.teams: .always])
        let controller = fixture.controller
        let first = try #require(controller.beginCheck())
        #expect(controller.beginCheck() == nil)
        controller.suspend()
        controller.complete(first, signal: .confirmed(teams))
        #expect(fixture.events.isEmpty)
        try fixture.see(.confirmed(teams))
        try fixture.see(.confirmed(teams))
        let prior = try #require(controller.beginCheck())
        fixture.available = false
        controller.refresh()
        fixture.available = true
        controller.complete(prior, signal: .confirmed(teams))
        try fixture.see(.confirmed(teams))
        #expect(fixture.events == ["teams start", "teams keep", "end"])
        controller.shutdown()
        #expect(controller.beginCheck() == nil)
        #expect(controller.status.previous == nil)
    }

    @Test func stalledObservationClosesTheLeaseAndThereIsNeverASecondPendingRead() throws {
        let fixture = Fixture([.teams: .always])
        let controller = fixture.controller
        try fixture.see(.confirmed(teams))
        let read = try #require(controller.beginCheck())
        fixture.second += 3
        #expect(controller.beginCheck() == nil)
        #expect(fixture.events == ["teams start", "end"])
        controller.complete(read, signal: .confirmed(teams))
        try fixture.see(.confirmed(teams))
        #expect(controller.status.active == nil)
        try fixture.see(.none)
        try fixture.see(.confirmed(teams))
        #expect(controller.status.active == teams)
    }

    @Test func aRevokedAudioLeaseCannotBeRenewedByAnotherSampleFromTheSameSession() throws {
        let fixture = Fixture([.teams: .always])
        let controller = fixture.controller
        try fixture.see(.confirmed(teams))
        fixture.granted = false
        try fixture.see(.confirmed(teams))
        #expect(controller.status.notice != nil)
        fixture.granted = true
        try fixture.see(.confirmed(teams))
        #expect(fixture.events == ["teams start", "teams keep", "end"])
        #expect(controller.status.active == nil)
    }

    @Test func anUnconfirmedZoomCallHasNoSoundAndAStaleMenuCannotStopANewCall() throws {
        let fixture = Fixture([.zoom: .ask, .webex: .always])
        let controller = fixture.controller
        try fixture.see(.possible(zoom))
        let offer = try #require(controller.status.offer)
        controller.respond(to: offer, accept: true)
        try fixture.see(.possible(zoom))
        try fixture.see(.possible(zoom))
        let episode = try #require(controller.status.episode)
        #expect(controller.status.active == zoom)
        controller.stop(episode)
        #expect(controller.status.previous?.app == .zoom)
        #expect(controller.status.previous?.microphoneOnly == true)
        #expect(fixture.events.isEmpty)
        try fixture.see(.none)
        try fixture.see(.confirmed(webex))
        controller.stop(episode)
        #expect(controller.status.active == webex)
        controller.set(.off, for: .webex)
        #expect(fixture.events == ["webex start", "end"])
        #expect(controller.status.active == nil)
    }

    @Test func offersAndUnconfirmedRequestsExpireWithoutAnAutomaticChoice() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.possible(teams))
        let offer = try #require(controller.status.offer)
        for _ in 0..<26 { try fixture.see(.possible(teams)) }
        controller.respond(to: offer, accept: true)
        #expect(controller.status.offer == nil)
        #expect(!controller.status.inCall)
        try fixture.see(.none)
        try fixture.see(.possible(teams))
        let next = try #require(controller.status.offer)
        controller.respond(to: next, accept: true)
        for _ in 0..<121 { try fixture.see(.possible(teams)) }
        try fixture.see(.confirmed(teams))
        #expect(controller.status.waiting == nil)
        #expect(fixture.events.isEmpty)
        #expect(fixture.saved.isEmpty)
    }

    @Test func recordingMenuHidesMeetingControlsOnLockAndOffersAStaleSafeStop() {
        var state = MenuState()
        state.isDatabaseOpen = true
        state.lastTick = .recording
        let token = UUID()
        state.meeting.active = teams
        state.meeting.episode = token
        let entry = MenuEntry.button(
            MenuButton(title: "Stop Meeting Notes", action: .stopMeeting(token))
        )
        #expect(MenuModel.entries(for: state).contains(entry))
        state.isAway = true
        #expect(!MenuModel.entries(for: state).contains(entry))
        state.isAway = false
        state.control.callMode = true
        #expect(!MenuModel.entries(for: state).contains(entry))
    }

    @Test func meetingSettingsAreIsolatedFromTestAndVerificationBuilds() {
        #expect(AppDelegate.usesMeetingPreferences(verification: false, hooks: false))
        #expect(!AppDelegate.usesMeetingPreferences(verification: true, hooks: false))
        #expect(!AppDelegate.usesMeetingPreferences(verification: false, hooks: true))
        #expect(!AppDelegate.usesMeetingPreferences(verification: true, hooks: true))
    }

    @Test func aCheckAlreadyUnderwayMayWithdrawButCannotExtendPermission() throws {
        for gap in [MeetingSignal.none, .uncertain, .possible(webex)] {
            let fixture = Fixture()
            let controller = fixture.controller
            try fixture.see(.confirmed(teams))
            let offer = try #require(controller.status.offer)
            let read = try #require(controller.beginCheck())
            controller.respond(to: offer, accept: true)
            controller.complete(read, signal: gap)
            try fixture.see(.confirmed(teams))
            #expect(fixture.events.isEmpty)
            #expect(controller.status.active == nil)
        }
    }

    @Test func aConfirmationCrossingTheDeadlineCannotStartAudio() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.possible(teams))
        let offer = try #require(controller.status.offer)
        controller.respond(to: offer, accept: true)
        for _ in 0..<119 { try fixture.see(.possible(teams)) }
        fixture.offset = .milliseconds(800)
        let read = try #require(controller.beginCheck())
        fixture.offset = .milliseconds(1200)
        controller.complete(read, signal: .confirmed(teams))
        #expect(controller.status.episode == nil)
        #expect(fixture.events.isEmpty)
        let notice = try #require(controller.status.notice)
        var state = MenuState()
        state.isDatabaseOpen = true
        state.lastTick = .recording
        state.meeting = controller.status
        let action = MenuButton(title: notice.menuTitle, action: .settings(.recording))
        #expect(MenuModel.entries(for: state).contains(.button(action)))
    }

    @Test func zoomOffersAndNotesRequireAMicrophone() throws {
        let fixture = Fixture([.zoom: .ask])
        let controller = fixture.controller
        fixture.mic = false
        try fixture.see(.possible(zoom))
        #expect(controller.status.offer == nil)
        fixture.mic = true
        try fixture.see(.possible(zoom))
        let offer = try #require(controller.status.offer)
        controller.respond(to: offer, accept: true)
        fixture.mic = false
        try fixture.see(.possible(zoom))
        #expect(controller.status.active == nil)
        #expect(controller.status.notice != nil)
        #expect(fixture.events.isEmpty)
    }

    @Test func anUnrelatedSettingCannotHideLostConfirmationFromAnOffer() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.confirmed(teams))
        let offered = try #require(controller.status.offer)
        let inFlight = try #require(controller.beginCheck())
        controller.set(.ask, for: .webex)
        controller.complete(inFlight, signal: .possible(teams))
        #expect(controller.status.offer == nil)
        controller.respond(to: offered, accept: true)
        try fixture.see(.confirmed(teams))
        #expect(fixture.events.isEmpty)
        #expect(controller.status.active == nil)
    }

    @Test func choosingAlwaysDuringAnOfferStillNeedsANewConfirmation() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.possible(teams))
        let offered = try #require(controller.status.offer)
        let oldCheck = try #require(controller.beginCheck())
        controller.set(.always, for: .teams)
        #expect(controller.status.offer == nil)
        controller.respond(to: offered, accept: false)
        controller.complete(oldCheck, signal: .confirmed(teams))
        #expect(fixture.events.isEmpty)
        try fixture.see(.confirmed(teams))
        #expect(fixture.events == ["teams start"])
        #expect(controller.status.active == teams)
    }

    @Test func losingTheNextSourcePreservesTheCompletedReview() throws {
        let fixture = Fixture([.teams: .always, .webex: .always])
        let controller = fixture.controller
        try fixture.see(.confirmed(teams))
        try fixture.see(.confirmed(teams))
        fixture.granted = false
        try fixture.see(.confirmed(webex))
        let result = try #require(controller.status.previous)
        #expect(result.app == .teams)
        #expect(result.end == fixture.start.addingTimeInterval(2))
        #expect(controller.status.active == nil)
        #expect(controller.status.notice != nil)
        #expect(fixture.events == ["teams start", "teams keep", "end", "webex start", "end"])
    }
}
