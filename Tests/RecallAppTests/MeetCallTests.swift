import Foundation
import IOKit.pwr_mgt
import RecallCore
import RecallScreen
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
            #expect(MeetCall.room(address) == "abc-defg-hij")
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
            #expect(MeetCall.room(address) == nil)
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
        var page = OpenPage.none
        var access: MeetingAccess? = MeetingAccess(exclusions: .defaults, hidden: ShareFilter())
        var known = [String?]()
        var holdsLooks = false
        var waiting: [@Sendable () -> Void] = []
        lazy var call = MeetCall(
            now: { [unowned self] in origin + .seconds(second) },
            look: { [unowned self] _, _, room in
                known.append(room)
                return page
            },
            run: { [unowned self] work in
                if holdsLooks { waiting.append(work) } else { work() }
            }
        )

        @discardableResult
        func check(
            _ source: MeetSource?,
            _ connected: Set<Int32> = [],
            at second: Int,
            _ page: OpenPage = .none,
            playing: Set<Int32> = []
        ) -> MeetCheck {
            self.second = second
            self.page = page
            for _ in 0..<2 {
                _ = call.check(source, playing: playing, connected: connected) { access }
            }
            return call.check(source, playing: playing, connected: connected) { access }
        }
    }

    private let a = OpenPage.found("aaa-aaaa-aaa")
    private let b = OpenPage.found("bbb-bbbb-bbb")

    @Test func chromeNeedsAConnectionAndAnOpenRoom() throws {
        let browser = Browser()
        #expect(browser.check(chrome, [], at: 0, a).call == nil)
        #expect(browser.check(chrome, [11, 99], at: 1, a).call == nil)
        #expect(browser.known.isEmpty)
        #expect(browser.check(chrome, [10], at: 2).call == nil)
        #expect(browser.check(chrome, [10], at: 3, a).call == nil)
        #expect(browser.known.count == 1)
        let call = try #require(browser.check(chrome, [10], at: 5, a).call)
        #expect(call.app == .meet && call.pid == 10 && call.call != nil)
        #expect(browser.check(chrome, [10], at: 6).call == call)
        #expect(browser.check(chrome, [10], at: 8).call == call)
        #expect(browser.known.last == .some("aaa-aaaa-aaa"))
        #expect(browser.check(chrome, [], at: 9, a) == MeetCheck())
        #expect(browser.check(chrome, [10], at: 10).call == nil)
    }

    @Test func aRecognizedCallIsForgottenWhenTheChecksStop() {
        let browser = Browser()
        #expect(browser.check(safari, at: 0, a).call != nil)
        #expect(browser.check(safari, at: 2).call != nil)
        #expect(browser.check(safari, at: 60).call == nil)
        #expect(browser.check(safari, at: 62, a).call == nil)
        #expect(browser.check(safari, at: 63, a).call != nil)
        let other = MeetSource(browser: .safari, pid: 20, audio: 22)
        #expect(browser.check(other, at: 64).call == nil)
    }

    @Test func aSlowBrowserNeverHoldsUpTheCheckAndALateAnswerIsIgnored() {
        let browser = Browser()
        browser.holdsLooks = true
        #expect(browser.check(chrome, [10], at: 0, a).call == nil)
        #expect(browser.check(chrome, [10], at: 2, a).call == nil)
        #expect(browser.waiting.count == 1)
        #expect(browser.check(chrome, [], at: 4, a).call == nil)
        browser.waiting.removeFirst()()
        #expect(browser.check(chrome, [10], at: 5, a).call == nil)
        #expect(browser.waiting.count == 1)
        browser.waiting.removeFirst()()
        #expect(browser.check(chrome, [10], at: 6, a).call != nil)
        for second in stride(from: 8, through: 14, by: 2) {
            #expect(browser.check(chrome, [10], at: second, a).call != nil)
        }
        #expect(browser.check(chrome, [10], at: 16, a).call == nil)
    }

    @Test func anotherRoomIsAnotherCall() throws {
        let browser = Browser()
        let first = try #require(browser.check(chrome, [10], at: 0, a).call)
        #expect(browser.check(chrome, [10], at: 1, b).call == first)
        let second = try #require(browser.check(chrome, [10], at: 2, b).call)
        #expect(second != first && second.pid == first.pid)
        #expect(browser.check(chrome, [10], at: 4, .unclear).call == nil)
        #expect(browser.check(chrome, [10], at: 7, a).call == first)
    }

    @Test func aShortMicrophoneGapStaysPartOfTheCall() {
        let gap = MeetCheck(isGap: true)
        let browser = Browser()
        #expect(browser.check(nil, [10], at: 0) == MeetCheck())
        #expect(browser.check(chrome, [10], at: 1, a).call != nil)
        for second in stride(from: 2, through: 40, by: 2) {
            #expect(browser.check(nil, [10], at: second) == gap)
        }
        #expect(browser.known.count == 1)
        #expect(browser.check(nil, [], at: 41, playing: [10]) == MeetCheck())
        #expect(browser.check(nil, [10], at: 42) == MeetCheck())

        let quiet = Browser()
        #expect(quiet.check(safari, at: 0, a).call != nil)
        for second in stride(from: 2, through: 40, by: 2) {
            #expect(quiet.check(nil, at: second, playing: [20]) == gap)
        }
        #expect(quiet.check(nil, at: 41) == MeetCheck())
        #expect(quiet.check(safari, at: 45, a).call != nil)
        #expect(quiet.check(nil, at: 47) == gap)
        #expect(quiet.check(nil, at: 49) == gap)
        #expect(quiet.check(nil, at: 51) == gap)
        #expect(quiet.check(nil, at: 53) == gap)
        #expect(quiet.check(nil, at: 55) == MeetCheck())
    }

    @Test func aRoomIsLookedForAgainAfterAGap() throws {
        let browser = Browser()
        let first = try #require(browser.check(chrome, [10], at: 0, a).call)
        #expect(browser.check(nil, [10], at: 1).isGap)
        browser.holdsLooks = true
        #expect(browser.check(chrome, [10], at: 2, b).call == nil)
        browser.waiting.removeFirst()()
        let second = try #require(browser.check(chrome, [10], at: 3, b).call)
        #expect(second != first)
    }

    @Test func aHiddenBrowserOrSiteIsNeverRead() {
        func exclusions(apps: Set<String> = [], hosts: [String] = []) -> ExclusionList {
            ExclusionList(bundleIDs: apps, hosts: hosts, privateWindowMarkers: ["Incognito"])
        }
        let chromeID = MeetBrowser.chrome.rawValue
        let left: [MeetingAccess?] = [
            nil,
            MeetingAccess(exclusions: exclusions(apps: [chromeID]), hidden: ShareFilter()),
            MeetingAccess(
                exclusions: exclusions(hosts: ["meet.google.com"]),
                hidden: ShareFilter()
            ),
            MeetingAccess(exclusions: exclusions(hosts: ["google.com"]), hidden: ShareFilter()),
            MeetingAccess(exclusions: exclusions(), hidden: ShareFilter(bundleIDs: [chromeID])),
            MeetingAccess(exclusions: exclusions(), hidden: ShareFilter(hosts: ["google.com"])),
        ]
        for access in left {
            let browser = Browser()
            #expect(browser.check(chrome, [10], at: 0, a).call != nil)
            let looks = browser.known.count
            browser.access = access
            #expect(browser.check(chrome, [10], at: 1, a) == MeetCheck())
            #expect(browser.check(chrome, [10], at: 5, a) == MeetCheck())
            #expect(browser.check(nil, [10], at: 6) == MeetCheck())
            #expect(browser.known.count == looks)
        }
        let other = MeetingAccess(
            exclusions: exclusions(apps: ["com.apple.Safari"], hosts: ["bank.example"]),
            hidden: ShareFilter()
        )
        #expect(other.offersMeet(in: .chrome))
        #expect(!other.offersMeet(in: .safari))
    }

    @Test func aPrivateOrUnnamedWindowIsNotRead() {
        var exclusions = ExclusionList.defaults
        func mayRead(_ title: String?) -> Bool {
            MeetingAccess(exclusions: exclusions, hidden: ShareFilter()).mayRead(windowTitle: title)
        }
        #expect(mayRead("Meet - Google Chrome"))
        #expect(!mayRead("Meet - Google Chrome (Incognito)"))
        #expect(!mayRead("Meet \u{2014} Private Browsing"))
        #expect(!mayRead(""))
        #expect(!mayRead(nil))
        exclusions.recordsPrivateWindows = true
        #expect(mayRead("Meet - Google Chrome (Incognito)"))
        #expect(mayRead(nil))
    }

    @Test func aGapIsNotTheEndOfTheCall() {
        for isGap in [false, true] {
            let reader = MeetingSignalReader(sample: {
                MeetingSignalSnapshot(
                    processes: [],
                    assertions: [],
                    meet: MeetCheck(isGap: isGap)
                )
            })
            #expect(reader.read(enabled: [.meet]) == (isGap ? .uncertain : .none))
        }
    }

    @Test func twoBrowsersCountAsNone() {
        #expect(MeetBrowser.safari.hasConnectionSignal == false)
        #expect(MeetBrowser.chrome.hasConnectionSignal)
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
        let room = MeetingEndpoint(app: .meet, pid: 10, call: 3)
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
                    meet: MeetCheck(
                        call: calls.next().map { MeetingEndpoint(app: .meet, pid: $0, call: 3) }
                    )
                )
            }).read(enabled: [.meet])
        }
        #expect(read(live: 10) == .possible(room))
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
        var starts = [Date]()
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
            finishMicrophone: { [unowned self] start, end, report in
                starts.append(start)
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

    @Test func aYesOrSkipBelongsToOneRoom() throws {
        let first = MeetingEndpoint(app: .meet, pid: 10, call: 1)
        let second = MeetingEndpoint(app: .meet, pid: 10, call: 2)
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.possible(first))
        controller.respond(to: try #require(controller.status.offer), accept: true)
        for _ in 0..<3 { try fixture.see(.possible(first)) }
        #expect(controller.status.active == first)
        try fixture.see(.possible(second))
        let review = try #require(controller.status.previous)
        #expect(review.end.timeIntervalSince(review.start) == 2)
        #expect(controller.status.active == nil)
        #expect(fixture.ends.count == 1)
        let offer = try #require(controller.status.offer)
        #expect(offer.endpoint == second)
        controller.respond(to: offer, accept: false)
        try fixture.see(.uncertain)
        for _ in 0..<2 { try fixture.see(.possible(second)) }
        #expect(controller.status.offer == nil)
        #expect(controller.status.active == nil)
        #expect(controller.status.previous == review)
    }

    @Test func aStoppedCallIsNotOfferedAgainAfterAGap() throws {
        let fixture = try finished {
            $0.controller.stop(try #require($0.controller.status.episode))
        }
        try fixture.see(.uncertain)
        for _ in 0..<2 { try fixture.see(.possible(meet)) }
        #expect(fixture.controller.status.offer == nil)
        try fixture.see(.none)
        try fixture.see(.possible(meet))
        #expect(fixture.controller.status.offer != nil)
    }

    private func finished(_ ending: (Fixture) throws -> Void) throws -> Fixture {
        let fixture = Fixture()
        try fixture.see(.possible(meet))
        fixture.controller.respond(to: try #require(fixture.controller.status.offer), accept: true)
        for _ in 0..<3 { try fixture.see(.possible(meet)) }
        try ending(fixture)
        return fixture
    }

    @Test(.timeLimit(.minutes(5)))
    func theEndStaysIncompleteUntilTheMicrophoneCatchesUp() async throws {
        let fixture = try finished { try $0.see(.none) }
        let controller = fixture.controller
        let review = try #require(controller.status.previous)
        #expect(fixture.ends == [fixture.start.addingTimeInterval(5)])
        #expect(review.noticed == fixture.ends[0])
        #expect(fixture.starts == [review.start])
        #expect(controller.incompleteReviews == [review.id])
        fixture.reports[0](true)
        while !controller.incompleteReviews.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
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

    @Test(.timeLimit(.minutes(5)), arguments: [false, true])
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
            while model.loading { try await Task.sleep(for: .milliseconds(10)) }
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
