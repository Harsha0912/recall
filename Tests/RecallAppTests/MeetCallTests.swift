import Foundation
import IOKit.pwr_mgt
import RecallCore
import RecallStorage
import Testing

@testable import RecallApp

struct MeetCallTests {
    private let chrome = MeetSource(browser: .chrome, pid: 10, audio: 11)
    private let safari = MeetSource(browser: .safari, pid: 20, audio: 21)

    @Test func onlyARoomAddressCounts() {
        for address in [
            "https://meet.google.com/abc-defg-hij",
            "https://meet.google.com/abc-defg-hij?authuser=1",
            "https://MEET.google.com/abc-defg-hij/",
        ] {
            #expect(MeetCall.isRoom(address))
        }
        for address in [
            "https://meet.google.com", "https://meet.google.com/",
            "https://meet.google.com/landing",
            "https://meet.google.com/new", "https://meet.google.com/abc-defg-hij/more",
            "http://meet.google.com/abc-defg-hij", "https://meet.google.com.example/abc-defg-hij",
            "https://example.com/meet.google.com/abc-defg-hij",
            "https://user@meet.google.com/abc-defg-hij", "https://meet.google.com:81/abc-defg-hij",
            "https://calendar.google.com/abc-defg-hij", "",
        ] {
            #expect(!MeetCall.isRoom(address))
        }
    }

    @Test func onlyChromeAndSafariAudioCounts() {
        #expect(MeetBrowser(audioBundle: "com.google.Chrome.helper") == .chrome)
        #expect(MeetBrowser(audioBundle: "com.google.Chrome") == .chrome)
        #expect(MeetBrowser(audioBundle: "com.apple.WebKit.GPU") == .safari)
        for other in ["com.google.Chrome.canary", "com.brave.Browser.helper", "us.zoom.xos", ""] {
            #expect(MeetBrowser(audioBundle: other) == nil)
        }
        #expect(MeetSource(audio: getpid(), bundle: "us.zoom.xos") == nil)
        #expect(MeetSource(audio: getpid(), bundle: "com.google.Chrome.helper") == nil)
    }

    @Test func aHelperIsTiedToTheAppThatStartedIt() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["600"]
        try child.run()
        defer { child.terminate() }
        #expect(MeetSource.parent(of: child.processIdentifier) == getpid())
        #expect(MeetSource.parent(of: -1) == nil)
    }

    private final class Browser: @unchecked Sendable {
        let origin = ContinuousClock.Instant.now
        var second = 0
        var open = false
        var looks = 0
        var holdsLooks = false
        var waiting: [@Sendable () -> Void] = []
        lazy var call = MeetCall(
            now: { [unowned self] in origin + .seconds(second) },
            isOpen: { [unowned self] _ in
                looks += 1
                return open
            },
            run: { [unowned self] work in
                if holdsLooks { waiting.append(work) } else { work() }
            }
        )

        func live(_ source: MeetSource?, _ connected: Set<Int32>, at second: Int, open: Bool)
            -> Bool
        {
            self.second = second
            self.open = open
            _ = call.isLive(source, connected: connected)
            return call.isLive(source, connected: connected)
        }
    }

    @Test func chromeNeedsAConnectionAndAnOpenRoom() {
        let browser = Browser()
        #expect(!browser.live(chrome, [], at: 0, open: true))
        #expect(!browser.live(chrome, [11, 99], at: 1, open: true))
        #expect(browser.looks == 0)
        #expect(!browser.live(chrome, [10], at: 2, open: false))
        #expect(!browser.live(chrome, [10], at: 3, open: true))
        #expect(browser.looks == 1)
        #expect(browser.live(chrome, [10], at: 5, open: true))
        #expect(browser.live(chrome, [10], at: 6, open: false))
        #expect(browser.looks == 2)
        #expect(!browser.live(chrome, [], at: 7, open: true))
        #expect(!browser.live(chrome, [10], at: 8, open: false))
        #expect(browser.looks == 3)
    }

    @Test func aRecognizedCallIsForgottenWhenTheMicrophoneOrTheChecksStop() {
        let browser = Browser()
        #expect(browser.live(safari, [], at: 0, open: true))
        #expect(browser.live(safari, [], at: 2, open: false))
        #expect(!browser.live(nil, [], at: 3, open: true))
        #expect(!browser.live(safari, [], at: 4, open: false))
        #expect(browser.live(safari, [], at: 8, open: true))
        #expect(!browser.live(safari, [], at: 60, open: false))
        #expect(browser.live(safari, [], at: 64, open: true))
        let other = MeetSource(browser: .safari, pid: 20, audio: 22)
        #expect(!browser.live(other, [], at: 65, open: false))
    }

    @Test func aSlowBrowserNeverHoldsUpTheCheckAndALateAnswerIsIgnored() {
        let browser = Browser()
        browser.holdsLooks = true
        #expect(!browser.live(chrome, [10], at: 0, open: true))
        #expect(!browser.live(chrome, [10], at: 5, open: true))
        #expect(browser.waiting.count == 1)
        #expect(!browser.live(chrome, [], at: 6, open: true))
        browser.waiting.removeFirst()()
        #expect(!browser.live(chrome, [10], at: 7, open: true))
        #expect(browser.waiting.count == 1)
        browser.waiting.removeFirst()()
        #expect(browser.live(chrome, [10], at: 8, open: true))
    }

    @Test func safariNeedsTheLeaveButtonAndTwoBrowsersCountAsNone() {
        #expect(MeetBrowser.safari.callButton == "Leave call")
        #expect(MeetBrowser.chrome.callButton == nil)
        #expect(MeetCall.only([chrome]) == chrome)
        #expect(MeetCall.only([chrome, safari]) == nil)
        #expect(MeetCall.only([]) == nil)
    }

    @Test func onlyAnActiveConnectionAssertionCounts() {
        func entry(_ name: String, _ level: Int) -> [String: Any] {
            [kIOPMAssertionNameKey: name, kIOPMAssertionLevelKey: NSNumber(value: level)]
        }
        let on = Int(kIOPMAssertionLevelOn)
        let held: [NSNumber: [[String: Any]]] = [
            1: [entry("Playing audio", on), entry("WebRTC has active PeerConnections", on)],
            2: [entry("WebRTC has active PeerConnections", 0)],
            3: [entry("Playing audio", on)],
            4: [],
        ]
        #expect(MeetingSignalHardware.connections(in: held) == [1])
    }

    @Test func theSignalOnlyEverOffersALiveCall() {
        let meet = MeetingEndpoint(app: .meet, pid: 10)
        func read(
            live: Int32?,
            input: Bool = true,
            second: Int32?? = nil,
            extra: [MeetingSignalProcess] = [],
            assertions: [MeetingSignalAssertion] = []
        ) -> MeetingSignal {
            let calls = Turns([live, second ?? live])
            return MeetingSignalReader(sample: {
                MeetingSignalSnapshot(
                    processes: [MeetingSignalProcess(endpoint: meet, input: input, output: true)]
                        + extra,
                    assertions: assertions,
                    meetCall: calls.next()
                )
            }).read(enabled: [.meet])
        }
        #expect(read(live: 10) == .possible(meet))
        #expect(read(live: nil) == .uncertain)
        #expect(read(live: 9) == .uncertain)
        #expect(read(live: 10, second: .some(nil)) == .uncertain)
        #expect(read(live: 10, input: false) == .uncertain)
        let teams = MeetingSignalProcess(
            endpoint: MeetingEndpoint(app: .teams, pid: 7),
            input: true,
            output: true
        )
        #expect(read(live: 10, extra: [teams]) == .uncertain)
        let call = MeetingSignalAssertion(
            pid: 7,
            name: "Microsoft Teams Call in progress",
            type: "PreventUserIdleDisplaySleep",
            level: Int(kIOPMAssertionLevelOn)
        )
        #expect(read(live: 10, assertions: [call]) == .uncertain)
    }

    private final class Turns: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Int32?]
        init(_ values: [Int32?]) { self.values = values }
        func next() -> Int32? { lock.withLock { values.isEmpty ? nil : values.removeFirst() } }
    }
}

@MainActor
struct MeetNotesTests {
    private let meet = MeetingEndpoint(app: .meet, pid: 10)

    @MainActor
    private final class Fixture {
        let origin = ContinuousClock.Instant.now
        let start = Date(timeIntervalSince1970: 10_000)
        var second = 0
        var microphone = true
        var sounds = 0
        var ends = [Date]()
        var reports = [@Sendable (Bool) -> Void]()
        var withdrawn = 0
        lazy var controller = MeetingController(
            preferences: [.meet: .ask],
            eligible: { true },
            micAvailable: { [unowned self] in microphone },
            save: { _, _ in },
            renew: { [unowned self] _, _ in
                sounds += 1
                return true
            },
            endAudio: {},
            finishMicrophone: { [unowned self] end, report in
                ends.append(end)
                reports.append(report)
                return { [unowned self] in withdrawn += 1 }
            },
            now: { [unowned self] in start.addingTimeInterval(Double(second)) },
            clock: { [unowned self] in origin.advanced(by: .seconds(second)) },
            schedulesChecks: false
        )

        func see(_ signal: MeetingSignal) throws {
            second += 1
            let check = try #require(controller.beginCheck())
            controller.complete(check, signal: signal)
        }
    }

    @Test func anAcceptedCallBecomesAMicrophoneReview() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.uncertain)
        #expect(controller.status.offer == nil)
        try fixture.see(.possible(meet))
        let offer = try #require(controller.status.offer)
        #expect(offer.endpoint == meet)
        #expect(controller.status.active == nil)
        controller.respond(to: offer, accept: true)
        for _ in 0..<3 { try fixture.see(.possible(meet)) }
        #expect(controller.status.caption == "Google Meet · Microphone notes")
        try fixture.see(.none)
        let review = try #require(controller.status.previous)
        #expect(review.app == .meet)
        #expect(review.end.timeIntervalSince(review.start) == 2)
        #expect(controller.status.active == nil)
        #expect(fixture.sounds == 0)
    }

    private func finished(_ ending: (Fixture) throws -> Void) throws -> Fixture {
        let fixture = Fixture()
        try fixture.see(.possible(meet))
        fixture.controller.respond(to: try #require(fixture.controller.status.offer), accept: true)
        for _ in 0..<3 { try fixture.see(.possible(meet)) }
        try ending(fixture)
        return fixture
    }

    @Test func theEndStaysIncompleteUntilTheMicrophoneCatchesUp() async throws {
        let fixture = try finished { try $0.see(.none) }
        let controller = fixture.controller
        let review = try #require(controller.status.previous)
        #expect(fixture.ends == [fixture.start.addingTimeInterval(5)])
        #expect(review.noticed == fixture.ends[0])
        #expect(controller.incompleteReviews == [review.id])
        fixture.reports[0](true)
        for _ in 0..<500 where !controller.incompleteReviews.isEmpty { await Task.yield() }
        #expect(controller.incompleteReviews.isEmpty)
    }

    @Test func aPauseOrStopLeavesTheReviewIncomplete() throws {
        let paused = try finished { $0.controller.suspend() }
        let stopped = try finished {
            $0.controller.stop(try #require($0.controller.status.episode))
        }
        for fixture in [paused, stopped] {
            let review = try #require(fixture.controller.status.previous)
            #expect(fixture.controller.incompleteReviews == [review.id])
            #expect(fixture.ends.isEmpty)
        }
        let after = try finished { try $0.see(.none) }
        after.controller.suspend()
        #expect(after.withdrawn == 1)
        #expect(!after.controller.incompleteReviews.isEmpty)
    }

    @Test func theOfferSaysWhoIsLeftOut() {
        let offer = MeetingOffer(id: UUID(), endpoint: meet)
        #expect(offer.explanation.contains("other people aren’t included"))
        #expect(offer.menuTitle == "Use My Microphone Only")
        let teams = MeetingOffer(id: UUID(), endpoint: MeetingEndpoint(app: .teams, pid: 1))
        #expect(teams.explanation.contains("add sound from this app"))
        #expect(teams.menuTitle == "Allow This App’s Audio During Call")
    }

    @Test func browserSoundNeverStartsEvenWithAClaimedConfirmation() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.possible(meet))
        controller.respond(to: try #require(controller.status.offer), accept: true)
        try fixture.see(.possible(meet))
        try fixture.see(.confirmed(meet))
        #expect(controller.status.active == nil)
        #expect(fixture.sounds == 0)
        controller.set(.always, for: .meet)
        #expect(controller.preferences[.meet] == .ask)
        #expect(
            MeetingController(
                preferences: [.meet: .always],
                eligible: { true },
                save: { _, _ in },
                renew: { _, _ in true },
                endAudio: {},
                schedulesChecks: false
            ).preferences[.meet] == nil
        )
    }

    @Test func skippingOrLosingTheMicrophoneMarksNothing() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.possible(meet))
        controller.respond(to: try #require(controller.status.offer), accept: false)
        for _ in 0..<3 { try fixture.see(.possible(meet)) }
        #expect(controller.status.offer == nil)
        #expect(controller.status.active == nil)
        try fixture.see(.none)
        #expect(controller.status.previous == nil)
        fixture.microphone = false
        try fixture.see(.possible(meet))
        #expect(controller.status.offer == nil)
        #expect(controller.status.notice == .microphone)
    }

    @Test(arguments: [false, true])
    func theReviewSaysWhoIsMissingAndWhenTheEndWasCut(late: Bool) async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let start = fixture.start
        let range = try #require(
            MeetingNotesRange(start: start, end: start.addingTimeInterval(20))
        )
        func insert(_ stream: AudioStream, _ from: Double, _ to: Double, _ text: String) throws {
            try fixture.context.database.transcripts.insert(
                TranscriptRecord(
                    stream: stream,
                    startedAt: start.addingTimeInterval(from),
                    endedAt: start.addingTimeInterval(to),
                    text: text
                )
            )
        }
        func review() async throws -> MeetingNotesModel {
            let model = MeetingNotesModel(
                context: fixture.context,
                range: range,
                app: .meet,
                noticed: range.end.addingTimeInterval(1),
                microphoneOnly: true,
                canAccess: { true }
            )
            model.refresh()
            for _ in 0..<500 where model.loading { try await Task.sleep(for: .milliseconds(10)) }
            #expect(!model.loading)
            return model
        }
        try insert(.mic, 4, 6, "I will send the drawing.")
        try insert(.system, 8, 9, "Sound from another tab")
        try insert(.system, 19, 22, "More of the other tab")
        let whole = try await review()
        #expect(whole.lines.map(\.quote) == ["I will send the drawing."])
        #expect(whole.source.contains("other people may be missing"))
        #expect(!whole.missesTheEnd)
        #expect(whole.contextText.contains("Use only microphone transcript"))
        #expect(!whole.contextText.contains(MeetingNotesModel.incompleteNote))
        try insert(.mic, 21.5, 22, "Talking after the call.")
        #expect(try await !review().missesTheEnd)
        try insert(.mic, late ? 20.2 : 19, late ? 20.8 : 21, "Thanks, goodbye.")
        let cut = try await review()
        #expect(cut.lines.count == 1)
        #expect(cut.missesTheEnd)
        #expect(cut.contextText.hasSuffix(MeetingNotesModel.incompleteNote))
    }
}
