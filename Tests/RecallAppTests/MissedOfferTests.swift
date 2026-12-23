import Foundation
import RecallProcessTestSupport
import Testing

@testable import RecallApp

@MainActor
struct MissedOfferTests {
    enum Gap: CaseIterable, Sendable {
        case unclear, slowCheck, noCheck, otherSetting
    }

    enum Refusal: CaseIterable, Sendable {
        case skip, skipInLobby, ignored, stop, lock, lockAfterLobby, off, failedSound, otherApp
        case lateSkip, lateStop
    }

    @MainActor
    private final class Fixture {
        let origin = ContinuousClock.Instant.now
        let start = Date(timeIntervalSince1970: 10_000)
        var time = Duration.zero
        var microphone = true
        var granted = true
        var messageIsOpen = false
        var events = [String]()
        var offers = [UUID]()
        var reports = [@Sendable (Bool) -> Void]()
        var microphoneGap: ClosedRange<Date>?
        private let initial: [MeetingApp: MeetingPreference]
        lazy var controller = MeetingController(
            preferences: initial,
            eligible: { true },
            micAvailable: { [unowned self] in microphone },
            save: { _, _ in },
            renew: { [unowned self] _, continuing in
                events.append(continuing ? "keep" : "start")
                return granted
            },
            endAudio: { [unowned self] in events.append("discard") },
            finishAudio: { [unowned self] report in
                events.append("finish")
                reports.append(report)
                return { [unowned self] in events.append("withdraw") }
            },
            microphoneGap: { [unowned self] in microphoneGap },
            now: { [unowned self] in
                start.addingTimeInterval(Double(time.components.seconds))
            },
            clock: { [unowned self] in origin + time },
            isMessageOpen: { [unowned self] in messageIsOpen },
            schedulesChecks: false
        )

        init(_ preferences: [MeetingApp: MeetingPreference]) {
            initial = preferences
        }

        func see(_ signal: MeetingSignal, times: Int = 1) throws {
            for _ in 0..<times {
                time += .seconds(1)
                let check = try #require(controller.beginCheck())
                controller.complete(check, signal: signal)
                if let offer = controller.status.offer, offers.last != offer.id {
                    offers.append(offer.id)
                }
            }
        }

        func answer(_ accept: Bool) throws {
            controller.respond(to: try #require(controller.status.offer), accept: accept)
        }

        func pass(_ gap: Gap, during signal: MeetingSignal) throws {
            switch gap {
            case .unclear: try see(.uncertain)
            case .slowCheck:
                time += .seconds(1)
                let check = try #require(controller.beginCheck())
                time += .milliseconds(1100)
                controller.complete(check, signal: signal)
            case .noCheck:
                time += .seconds(3)
                let check = try #require(controller.beginCheck())
                controller.complete(check, signal: .uncertain)
            case .otherSetting:
                time += .seconds(1)
                let check = try #require(controller.beginCheck())
                controller.set(.ask, for: .webex)
                controller.complete(check, signal: .uncertain)
            }
        }
    }

    private func endpoint(_ app: MeetingApp) -> MeetingEndpoint {
        MeetingEndpoint(app: app, pid: 42)
    }

    private func teams(output: Bool, call: Bool) -> MeetingSignal {
        let snapshot = MeetingSignalSnapshot(
            processes: [
                MeetingSignalProcess(endpoint: endpoint(.teams), input: true, output: output)
            ],
            assertions: call
                ? [
                    MeetingSignalAssertion(
                        pid: 42,
                        name: "Microsoft Teams Call in progress",
                        type: "PreventUserIdleDisplaySleep",
                        level: 255
                    )
                ] : []
        )
        return MeetingSignalReader(sample: { snapshot }).read(enabled: [.teams])
    }

    @Test(arguments: [false, true])
    func joiningBeforeTeamsPlaysSoundStillAsks(acceptedInTheLobby: Bool) throws {
        let fixture = Fixture([.teams: .ask])
        try fixture.see(teams(output: false, call: false), times: 4)
        if acceptedInTheLobby { try fixture.answer(true) }
        try fixture.see(teams(output: false, call: true))
        #expect(!fixture.controller.status.inCall)
        try fixture.see(teams(output: true, call: true), times: 3)
        #expect(fixture.offers.count == 2)
        #expect(fixture.events.isEmpty)
        try fixture.answer(true)
        #expect(fixture.events.isEmpty)
        try fixture.see(teams(output: true, call: true))
        #expect(fixture.events == ["start"])
        #expect(fixture.controller.status.active == endpoint(.teams))
    }

    @Test(arguments: [MeetingApp.teams, .webex, .zoom])
    func aLobbyOfferThatExpiredIsMadeAgainOnlyWhenTheCallStarts(_ app: MeetingApp) throws {
        let fixture = Fixture([app: .ask])
        try fixture.see(.possible(endpoint(app)), times: 60)
        #expect(fixture.offers.count == 1)
        #expect(fixture.controller.status.offer == nil)
        try fixture.see(.confirmed(endpoint(app)))
        #expect(fixture.offers.count == 2)
        #expect(fixture.events.isEmpty)
        try fixture.answer(true)
        try fixture.see(.confirmed(endpoint(app)))
        #expect(fixture.events == ["start"])
    }

    @Test(arguments: [MeetingApp.teams, .webex, .zoom], [5, 20, 24])
    func anOfferFromTheLobbyGetsItsFullTimeInTheCall(_ app: MeetingApp, lobby: Int) throws {
        let fixture = Fixture([app: .ask])
        let call = MeetingSignal.confirmed(endpoint(app))
        try fixture.see(.possible(endpoint(app)), times: lobby)
        try fixture.see(call, times: 25)
        #expect(fixture.offers.count == 1)
        #expect(fixture.controller.status.offer != nil)
        try fixture.see(call, times: 60)
        #expect(fixture.controller.status.offer == nil)
        #expect(fixture.offers.count == 1)
        #expect(fixture.events.isEmpty)
    }

    @Test(arguments: [MeetingApp.teams, .webex, .zoom])
    func anOfferBehindAMessageKeepsItsTimeUntilTheMessageIsClosed(_ app: MeetingApp) throws {
        let fixture = Fixture([app: .ask])
        let call = MeetingSignal.confirmed(endpoint(app))
        fixture.messageIsOpen = true
        try fixture.see(call, times: 600)
        #expect(fixture.offers.count == 1)
        #expect(fixture.controller.status.offer != nil)
        #expect(fixture.events.isEmpty)
        fixture.messageIsOpen = false
        try fixture.see(call, times: 24)
        try fixture.answer(true)
        try fixture.see(call)
        #expect(fixture.events == ["start"])
        fixture.controller.stop(try #require(fixture.controller.status.episode))

        let ignored = Fixture([app: .ask])
        ignored.messageIsOpen = true
        try ignored.see(call, times: 60)
        ignored.messageIsOpen = false
        try ignored.see(call, times: 26)
        #expect(ignored.controller.status.offer == nil)
        #expect(ignored.events.isEmpty)
    }

    @Test(arguments: [MeetingSignal.uncertain, .none])
    func aLateStopDiscardsTheEndThatIsStillBeingSaved(_ ending: MeetingSignal) throws {
        let fixture = Fixture([.teams: .ask])
        let controller = fixture.controller
        let call = MeetingSignal.confirmed(endpoint(.teams))
        try fixture.see(call)
        try fixture.answer(true)
        try fixture.see(call, times: 2)
        let first = try #require(controller.status.episode)
        try fixture.see(ending)
        #expect(fixture.events == ["start", "keep", "finish"])
        controller.stop(first)
        controller.stop(first)
        #expect(fixture.events == ["start", "keep", "finish", "withdraw"])
        #expect(controller.status.previous != nil)
        #expect(!controller.incompleteReviews.isEmpty)
    }

    @Test func aLateSkipOrAnOlderStopKeepsTheEndOfAnotherCall() throws {
        let fixture = Fixture([.teams: .ask])
        let controller = fixture.controller
        let call = MeetingSignal.confirmed(endpoint(.teams))
        try fixture.see(call)
        let offer = try #require(controller.status.offer)
        try fixture.answer(true)
        try fixture.see(call)
        let first = try #require(controller.status.episode)
        try fixture.see(.none)
        try fixture.see(call)
        try fixture.answer(true)
        try fixture.see(call, times: 2)
        try fixture.see(.uncertain)
        let events = fixture.events
        controller.stop(first)
        controller.respond(to: offer, accept: false)
        #expect(fixture.events == events)
        try fixture.see(call)
        #expect(controller.status.offer != nil)
    }

    @Test func aLateStopAlsoEndsSoundThatAlwaysRestarted() throws {
        let fixture = Fixture([.teams: .ask])
        let controller = fixture.controller
        let call = MeetingSignal.confirmed(endpoint(.teams))
        try fixture.see(call)
        try fixture.answer(true)
        try fixture.see(call)
        let first = try #require(controller.status.episode)
        controller.set(.always, for: .teams)
        try fixture.see(.uncertain)
        try fixture.see(call)
        #expect(controller.status.active == endpoint(.teams))
        controller.stop(first)
        #expect(controller.status.active == nil)
        #expect(fixture.events.last == "discard")
        try fixture.see(call, times: 5)
        #expect(controller.status.active == nil)
    }

    @Test func anOldCardCannotRefuseTheNextCall() throws {
        let fixture = Fixture([.teams: .ask])
        let call = MeetingSignal.confirmed(endpoint(.teams))
        try fixture.see(call)
        let old = try #require(fixture.controller.status.offer)
        try fixture.see(.none)
        try fixture.see(call)
        fixture.controller.respond(to: old, accept: false)
        #expect(fixture.controller.status.offer != nil)
        try fixture.answer(true)
        try fixture.see(call)
        #expect(fixture.events == ["start"])
    }

    @Test func anOldCardCannotRefuseAnotherApp() throws {
        let fixture = Fixture([.teams: .ask, .webex: .ask])
        try fixture.see(.confirmed(endpoint(.teams)))
        let old = try #require(fixture.controller.status.offer)
        try fixture.see(.confirmed(endpoint(.webex)))
        fixture.controller.respond(to: old, accept: false)
        #expect(fixture.controller.status.offer?.endpoint == endpoint(.webex))
    }

    @Test func soundLostBeforeANewOfferMarksOnlyTheReviewItBelongsTo() async throws {
        let fixture = Fixture([.teams: .ask])
        let controller = fixture.controller
        let call = MeetingSignal.confirmed(endpoint(.teams))
        try fixture.see(call)
        try fixture.answer(true)
        try fixture.see(call, times: 4)
        try fixture.see(.uncertain)
        let first = try #require(controller.status.previous)
        controller.audioLost(first.start.addingTimeInterval(1)...first.end)
        try fixture.see(call, times: 3)
        #expect(controller.status.offer != nil)
        #expect(controller.status.active == nil)
        #expect(fixture.events.filter { $0 == "start" }.count == 1)
        fixture.reports[0](true)
        try await waitUntil("the end of the call to be saved") { !controller.savingCallEnd }
        #expect(controller.incompleteReviews == [first.id])
        try fixture.answer(true)
        try fixture.see(call, times: 4)
        try fixture.see(.none)
        let second = try #require(controller.status.previous)
        #expect(second.start > first.end)
        fixture.reports[1](true)
        try await waitUntil("the second review to be complete") {
            !controller.incompleteReviews.contains(second.id)
        }
        #expect(controller.incompleteReviews == [first.id])
    }

    @Test(arguments: [false, true])
    func aGapAcrossBothNotesMarksBothReviews(microphoneStopped: Bool) async throws {
        let fixture = Fixture([.teams: .ask])
        let controller = fixture.controller
        let call = MeetingSignal.confirmed(endpoint(.teams))
        func notes() throws {
            try fixture.see(call)
            try fixture.answer(true)
            try fixture.see(call, times: 5)
        }
        try notes()
        if microphoneStopped {
            let stopped = fixture.start.addingTimeInterval(4)
            fixture.microphoneGap = stopped...stopped.addingTimeInterval(20)
        }
        try fixture.see(.uncertain)
        let first = try #require(controller.status.previous)
        fixture.reports[0](true)
        try notes()
        if !microphoneStopped {
            controller.audioLost(first.end.addingTimeInterval(-1)...first.end.addingTimeInterval(5))
        }
        try fixture.see(.none)
        let second = try #require(controller.status.previous)
        #expect(second.id != first.id)
        fixture.reports[1](true)
        try await waitUntil("the end of the call to be saved") { !controller.savingCallEnd }
        #expect(controller.incompleteReviews == [first.id, second.id])
    }

    @Test func skippingANewOfferLeavesTheFirstReviewAlone() throws {
        let fixture = Fixture([.zoom: .ask])
        let call = MeetingSignal.confirmed(endpoint(.zoom))
        try fixture.see(call)
        try fixture.answer(true)
        try fixture.see(call, times: 3)
        try fixture.see(.uncertain)
        let review = try #require(fixture.controller.status.previous)
        try fixture.see(call)
        try fixture.answer(false)
        try fixture.see(call, times: 5)
        #expect(fixture.events == ["start", "keep", "keep", "finish"])
        #expect(fixture.controller.status.previous == review)
    }

    @Test func aLongWaitInTheLobbyAsksAgainWhenTheCallStarts() throws {
        let fixture = Fixture([.teams: .ask])
        let teams = endpoint(.teams)
        try fixture.see(.possible(teams))
        try fixture.answer(true)
        try fixture.see(.possible(teams), times: 125)
        #expect(fixture.controller.status.notice == .notConfirmed)
        #expect(!fixture.controller.status.inCall)
        try fixture.see(.confirmed(teams), times: 2)
        #expect(fixture.events.isEmpty)
        #expect(fixture.offers.count == 2)
        try fixture.answer(true)
        try fixture.see(.confirmed(teams))
        #expect(fixture.events == ["start"])
    }

    @Test(arguments: Gap.allCases, [MeetingApp.teams, .zoom, .meet])
    func aBriefGapAsksAgainAndNeverUsesTheOldYes(_ gap: Gap, _ app: MeetingApp) throws {
        let call = MeetingSignal.confirmed(endpoint(app))
        for accepted in [false, true] {
            let fixture = Fixture([app: .ask])
            let controller = fixture.controller
            try fixture.see(call)
            let old = try #require(controller.status.offer)
            if accepted {
                try fixture.answer(true)
                try fixture.see(call, times: 2)
                #expect(controller.status.active == endpoint(app))
            }
            try fixture.pass(gap, during: call)
            #expect(controller.status.active == nil)
            #expect(controller.status.offer == nil)
            fixture.events = []
            try fixture.see(call, times: 3)
            #expect(controller.status.offer != nil)
            controller.respond(to: old, accept: true)
            try fixture.see(call)
            #expect(controller.status.active == nil)
            #expect(fixture.events.isEmpty)
            try fixture.answer(true)
            try fixture.see(call)
            #expect(fixture.events == ["start"])
        }
    }

    @Test(arguments: [MeetingApp.teams, .webex, .meet])
    func aSecondCallWithoutAQuietMomentGetsItsOwnOffer(_ app: MeetingApp) throws {
        let fixture = Fixture([app: .ask])
        let call = MeetingSignal.confirmed(endpoint(app))
        let between = app == .meet ? MeetingSignal.uncertain : .possible(endpoint(app))
        try fixture.see(call)
        try fixture.answer(true)
        try fixture.see(call, times: 3)
        try fixture.see(between, times: 5)
        #expect(fixture.events == ["start", "keep", "keep", "finish"])
        #expect(fixture.offers.count == 1)
        try fixture.see(call, times: 3)
        #expect(fixture.offers.count == 2)
        #expect(fixture.events == ["start", "keep", "keep", "finish"])
        try fixture.answer(true)
        try fixture.see(call)
        #expect(fixture.events.last == "start")
    }

    @Test func aMicrophoneThatComesBackInTheLobbyGetsANewOffer() throws {
        let fixture = Fixture([.zoom: .ask])
        let zoom = endpoint(.zoom)
        try fixture.see(.possible(zoom))
        fixture.microphone = false
        try fixture.see(.possible(zoom), times: 3)
        #expect(fixture.controller.status.offer == nil)
        #expect(fixture.controller.status.notice == .microphone)
        fixture.microphone = true
        try fixture.see(.confirmed(zoom))
        #expect(fixture.offers.count == 2)
        #expect(fixture.events.isEmpty)
    }

    @Test func aLateYesStartsNothingAndTheCallAsksAgain() throws {
        let fixture = Fixture([.teams: .ask])
        let teams = endpoint(.teams)
        try fixture.see(.confirmed(teams))
        fixture.time += .milliseconds(2500)
        try fixture.answer(true)
        #expect(!fixture.controller.status.inCall)
        try fixture.see(.confirmed(teams), times: 2)
        #expect(fixture.events.isEmpty)
        #expect(fixture.offers.count == 2)
    }

    @Test func alwaysStartsAfterAGapInTheLobbyButNotAfterOneInTheCall() throws {
        let fixture = Fixture([.webex: .always])
        let webex = endpoint(.webex)
        try fixture.see(.possible(webex))
        try fixture.see(.uncertain)
        try fixture.see(.possible(webex), times: 3)
        #expect(fixture.events.isEmpty)
        try fixture.see(.confirmed(webex))
        #expect(fixture.events == ["start"])
        try fixture.see(.uncertain)
        try fixture.see(.confirmed(webex), times: 5)
        #expect(fixture.events == ["start", "finish"])
        #expect(fixture.offers.isEmpty)
    }

    @Test(arguments: Refusal.allCases)
    func aRefusalLastsUntilTheAppIsQuiet(_ refusal: Refusal) throws {
        let fixture = Fixture([.teams: .ask, .webex: .ask])
        let controller = fixture.controller
        let teams = endpoint(.teams)
        let inLobby = refusal == .skipInLobby || refusal == .lockAfterLobby
        try fixture.see(inLobby ? .possible(teams) : .confirmed(teams))
        switch refusal {
        case .skip, .skipInLobby: try fixture.answer(false)
        case .ignored: try fixture.see(.confirmed(teams), times: 26)
        case .stop:
            try fixture.answer(true)
            try fixture.see(.confirmed(teams))
            controller.stop(try #require(controller.status.episode))
        case .lock: controller.suspend()
        case .lockAfterLobby:
            try fixture.see(.possible(teams), times: 26)
            controller.suspend()
        case .off:
            controller.set(.off, for: .teams)
            controller.set(.ask, for: .teams)
        case .failedSound:
            try fixture.answer(true)
            fixture.granted = false
            try fixture.see(.confirmed(teams))
            fixture.granted = true
        case .otherApp:
            try fixture.see(.confirmed(endpoint(.webex)))
            try fixture.answer(false)
        case .lateSkip:
            let old = try #require(controller.status.offer)
            try fixture.see(.uncertain)
            controller.respond(to: old, accept: false)
        case .lateStop:
            try fixture.answer(true)
            try fixture.see(.confirmed(teams))
            let old = try #require(controller.status.episode)
            try fixture.see(.uncertain)
            try fixture.see(.confirmed(teams))
            #expect(controller.status.offer != nil)
            controller.stop(old)
            #expect(controller.status.offer == nil)
        }
        let (events, offers) = (fixture.events, fixture.offers)
        try fixture.see(.uncertain)
        try fixture.see(.possible(teams), times: 3)
        try fixture.see(.confirmed(teams), times: 40)
        #expect(fixture.offers == offers)
        #expect(fixture.events == events)
        #expect(controller.status.active == nil)
        try fixture.see(.none)
        try fixture.see(.confirmed(teams))
        #expect(fixture.offers.count == offers.count + 1)
        #expect(fixture.events == events)
    }

    @Test func soundThatAPrivateWindowStoppedIsNotOfferedAgainInThatCall() throws {
        let fixture = Fixture([.meet: .ask])
        let call = MeetingSignal.confirmed(endpoint(.meet))
        try fixture.see(call)
        try fixture.answer(true)
        try fixture.see(call)
        fixture.granted = false
        try fixture.see(call)
        #expect(fixture.controller.status.microphoneOnly)
        fixture.granted = true
        try fixture.see(.uncertain)
        try fixture.see(call, times: 5)
        #expect(fixture.offers.count == 1)
        #expect(fixture.events == ["start", "keep", "discard"])
    }

    @Test func hidingTheBrowserClosesTheOfferUntilItIsShownAgain() throws {
        let fixture = Fixture([.meet: .ask])
        let meet = endpoint(.meet)
        try fixture.see(.confirmed(meet))
        let old = try #require(fixture.controller.status.offer)
        try fixture.see(.possible(meet), times: 3)
        #expect(fixture.controller.status.offer == nil)
        try fixture.see(.confirmed(meet))
        #expect(fixture.offers.count == 2)
        fixture.controller.respond(to: old, accept: true)
        try fixture.see(.confirmed(meet))
        #expect(fixture.events.isEmpty)
        try fixture.answer(true)
        try fixture.see(.confirmed(meet))
        #expect(fixture.events == ["start"])
    }

    @Test func hidingRightAfterTheYesIsNotOfferedAgainInThatCall() throws {
        let fixture = Fixture([.meet: .ask])
        let meet = endpoint(.meet)
        try fixture.see(.confirmed(meet))
        try fixture.answer(true)
        try fixture.see(.possible(meet))
        try fixture.see(.confirmed(meet), times: 2)
        #expect(fixture.controller.status.microphoneOnly)
        try fixture.see(.uncertain)
        try fixture.see(.confirmed(meet), times: 5)
        #expect(fixture.offers.count == 1)
        #expect(fixture.events.isEmpty)
    }

    @Test(arguments: [MeetingApp.meet, .zoom])
    func soundThatStoppedDuringTheNotesIsNotOfferedAgainInThatCall(_ app: MeetingApp) throws {
        let fixture = Fixture([app: .ask])
        let call = MeetingSignal.confirmed(endpoint(app))
        try fixture.see(call)
        try fixture.answer(true)
        try fixture.see(call, times: 2)
        try fixture.see(.possible(endpoint(app)), times: 2)
        #expect(fixture.controller.status.microphoneOnly)
        try fixture.see(.uncertain)
        #expect(fixture.controller.status.active == nil)
        try fixture.see(call, times: 5)
        #expect(fixture.offers.count == 1)
        #expect(fixture.events == ["start", "keep", "finish"])
        try fixture.see(.none)
        try fixture.see(call)
        #expect(fixture.offers.count == 2)
    }

    @Test(arguments: [(MeetingApp.meet, 0), (.meet, 2), (.zoom, 2)])
    func aMissingMicrophoneDoesNotBringBackSoundThatStopped(app: MeetingApp, heard: Int) throws {
        let fixture = Fixture([app: .ask])
        let call = MeetingSignal.confirmed(endpoint(app))
        try fixture.see(call)
        try fixture.answer(true)
        try fixture.see(call, times: heard)
        fixture.microphone = false
        try fixture.see(.possible(endpoint(app)))
        #expect(fixture.controller.status.active == nil)
        fixture.microphone = true
        let events = fixture.events
        try fixture.see(call, times: 5)
        #expect(fixture.offers.count == 1)
        #expect(fixture.events == events)
        try fixture.see(.none)
        try fixture.see(call)
        #expect(fixture.offers.count == 2)
    }

    @Test func aFlickeringZoomHelperNeitherExtendsNorUsesUpTheOffer() throws {
        let fixture = Fixture([.zoom: .ask])
        let zoom = endpoint(.zoom)
        try fixture.see(.confirmed(zoom))
        for _ in 0..<12 {
            try fixture.see(.possible(zoom))
            try fixture.see(.confirmed(zoom))
        }
        #expect(fixture.offers.count == 1)
        #expect(fixture.controller.status.offer != nil)
        try fixture.see(.possible(zoom))
        #expect(fixture.controller.status.offer == nil)
        try fixture.see(.confirmed(zoom))
        #expect(fixture.controller.status.offer == nil)

        let lobby = Fixture([.zoom: .ask])
        try lobby.see(.confirmed(zoom))
        try lobby.see(.possible(zoom), times: 40)
        #expect(lobby.controller.status.offer == nil)
        try lobby.see(.confirmed(zoom))
        #expect(lobby.offers.count == 2)
        #expect(lobby.events.isEmpty)
    }

    @Test func aSignalThatKeepsDroppingStopsAsking() throws {
        let fixture = Fixture([.teams: .ask])
        for _ in 0..<20 {
            try fixture.see(.confirmed(endpoint(.teams)), times: 2)
            try fixture.see(.uncertain)
        }
        #expect(fixture.offers.count == 4)
        #expect(fixture.events.isEmpty)
    }
}
