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
            #expect((MeetCall.room(address) != nil))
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
            #expect(!(MeetCall.room(address) != nil))
        }
    }

    @Test func theRoomIsReadFromTheAddress() {
        #expect(MeetCall.room("https://meet.google.com/ABC-defg-hij?pli=1") == "abc-defg-hij")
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
        var found = false
        var page = CallPageState.open
        var finds = 0
        var holds = false
        var waiting: [@Sendable () -> Void] = []
        lazy var call = MeetCall(
            now: { [unowned self] in origin + .seconds(second) },
            find: { [unowned self] _ in
                finds += 1
                guard found else { return nil }
                return { [unowned self] in page }
            },
            run: { [unowned self] work in
                if holds { waiting.append(work) } else { work() }
            }
        )

        func live(_ source: MeetSource?, _ connected: Set<Int32>, at second: Int) -> Bool {
            self.second = second
            _ = call.isLive(source, connected: connected)
            return call.isLive(source, connected: connected)
        }
    }

    @Test func chromeNeedsAConnectionAndAnOpenRoom() {
        let browser = Browser()
        browser.found = true
        #expect(!browser.live(chrome, [], at: 0))
        #expect(!browser.live(chrome, [11, 99], at: 1))
        #expect(browser.finds == 0)
        browser.found = false
        #expect(!browser.live(chrome, [10], at: 2))
        browser.found = true
        #expect(!browser.live(chrome, [10], at: 3))
        #expect(browser.finds == 1)
        #expect(browser.live(chrome, [10], at: 5))
        for second in 6..<30 { #expect(browser.live(chrome, [10], at: second)) }
        #expect(browser.finds == 2)
        #expect(!browser.live(chrome, [], at: 30))
        browser.found = false
        #expect(!browser.live(chrome, [10], at: 31))
    }

    @Test func aCallEndsWhenItsPageGoesOrCannotBeRead() {
        for page in [CallPageState.gone, .unreadable] {
            let browser = Browser()
            browser.found = true
            #expect(browser.live(chrome, [10], at: 0))
            #expect(browser.live(chrome, [10], at: 1))
            browser.found = false
            browser.page = page
            #expect(browser.live(chrome, [10], at: 2) == (page == .unreadable))
            #expect(browser.live(chrome, [10], at: 6) == (page == .unreadable))
            #expect(!browser.live(chrome, [10], at: 7))
            #expect(!browser.live(chrome, [10], at: 20))
        }
    }

    @Test func oneUnreadablePageDoesNotEndACall() {
        let browser = Browser()
        browser.found = true
        #expect(browser.live(safari, [], at: 0))
        browser.page = .unreadable
        #expect(browser.live(safari, [], at: 1))
        browser.page = .open
        #expect(browser.live(safari, [], at: 2))
        #expect(browser.live(safari, [], at: 7))
    }

    @Test func aRecognizedCallIsForgottenWhenTheMicrophoneOrTheChecksStop() {
        let browser = Browser()
        browser.found = true
        #expect(browser.live(safari, [], at: 0))
        #expect(!browser.live(nil, [], at: 1))
        #expect(browser.live(safari, [], at: 2))
        browser.found = false
        #expect(!browser.live(safari, [], at: 60))
        browser.found = true
        #expect(browser.live(safari, [], at: 64))
        browser.found = false
        let other = MeetSource(browser: .safari, pid: 20, audio: 22)
        #expect(!browser.live(other, [], at: 65))
    }

    @Test func aSlowBrowserNeverHoldsUpTheCheckAndALateAnswerIsIgnored() {
        let browser = Browser()
        browser.found = true
        browser.holds = true
        #expect(!browser.live(chrome, [10], at: 0))
        #expect(!browser.live(chrome, [10], at: 5))
        #expect(browser.waiting.count == 1)
        #expect(!browser.live(chrome, [], at: 6))
        browser.waiting.removeFirst()()
        #expect(!browser.live(chrome, [10], at: 7))
        #expect(browser.waiting.count == 1)
        browser.waiting.removeFirst()()
        #expect(browser.live(chrome, [10], at: 8))
        #expect(!browser.live(chrome, [10], at: 13))
    }

    @Test func safariHasNoConnectionSignalAndTwoBrowsersCountAsNone() {
        #expect(MeetBrowser.chrome.hasConnectionSignal)
        #expect(!MeetBrowser.safari.hasConnectionSignal)
        #expect(MeetCall.button == "Leave call")
        #expect(MeetCall.only([chrome]) == chrome)
        #expect(MeetCall.only([chrome, safari]) == nil)
        #expect(MeetCall.only([]) == nil)
    }

    @Test func aHiddenBrowserOrSiteIsNeverHeard() {
        let now = Date(timeIntervalSince1970: 10_000)
        func hears(_ filter: ShareFilter) -> Bool {
            MeetCall.mayHear(bundleID: "com.google.Chrome", hidden: filter, at: now)
        }
        #expect(hears(ShareFilter(bundleIDs: ["com.apple.Safari"], hosts: ["example.com"])))
        #expect(!hears(ShareFilter(bundleIDs: ["com.google.Chrome"], hosts: [])))
        #expect(!hears(ShareFilter(bundleIDs: [], hosts: ["meet.google.com"])))
        func hiding(_ from: Double, _ to: Double) -> ShareFilter {
            ShareFilter(intervals: [
                AppHideInterval(
                    bundleID: "com.google.Chrome",
                    start: now.addingTimeInterval(from),
                    end: now.addingTimeInterval(to)
                )
            ])
        }
        #expect(!hears(hiding(-5, 5)))
        #expect(hears(hiding(-5, -1)))
    }

    @Test func aHiddenBrowserIsRefusedAndTheStrictRulesStartBeforeTheSound() {
        let browser = Browser()
        let call = browser.call
        let now = Date(timeIntervalSince1970: 10_000)
        var updates = [Bool]()
        func renew(
            _ app: MeetingApp,
            _ hidden: () throws -> ShareFilter = { ShareFilter() }
        ) -> Bool {
            call.renewSound(
                of: MeetingEndpoint(app: app, pid: 10),
                bundleID: "com.google.Chrome",
                hidden: hidden,
                at: now,
                update: {
                    updates.append(call.hearsBrowser)
                    return true
                }
            )
        }
        #expect(!renew(.meet) { ShareFilter(bundleIDs: ["com.google.Chrome"]) })
        #expect(!renew(.meet) { throw CancellationError() })
        #expect(updates.isEmpty)
        #expect(renew(.teams) { throw CancellationError() })
        #expect(updates == [false])
        #expect(renew(.meet))
        #expect(updates == [false, true])
        browser.second = 59
        #expect(renew(.teams))
        #expect(call.hearsBrowser)
        browser.second = 60
        #expect(!call.hearsBrowser)
    }

    @Test func aMeetCallTakesItsBundleFromAKnownBrowser() {
        #expect(MeetingEndpoint(app: .meet, pid: getpid()).bundleID == nil)
        #expect(MeetingEndpoint(app: .teams, pid: 1).bundleID == "com.microsoft.teams2")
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

    @Test func onlyALiveCallIsConfirmed() {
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
        #expect(read(live: 10) == .confirmed(meet))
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
        var granted = true
        var events = [String]()
        var ends = [Date]()
        var reports = [@Sendable (Bool) -> Void]()
        var withdrawn = 0
        lazy var controller = MeetingController(
            preferences: [.meet: .ask],
            eligible: { true },
            micAvailable: { [unowned self] in microphone },
            save: { _, _ in },
            renew: { [unowned self] _, continuing in
                events.append(continuing ? "keep" : "start")
                return granted
            },
            endAudio: { [unowned self] in events.append("discard") },
            finishAudio: { [unowned self] _ in
                events.append("finish")
                return { [unowned self] in events.append("withdraw") }
            },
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

    private func recording() throws -> Fixture {
        let fixture = Fixture()
        try fixture.see(.confirmed(meet))
        fixture.controller.respond(to: try #require(fixture.controller.status.offer), accept: true)
        for _ in 0..<3 { try fixture.see(.confirmed(meet)) }
        #expect(fixture.events == ["start", "keep", "keep"])
        fixture.events = []
        return fixture
    }

    @Test func browserSoundNeedsAYesOnEveryCall() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.uncertain)
        #expect(controller.status.offer == nil)
        for _ in 0..<3 { try fixture.see(.confirmed(meet)) }
        #expect(controller.status.offer?.endpoint == meet)
        #expect(controller.status.active == nil)
        #expect(fixture.events.isEmpty)
        for _ in 0..<30 { try fixture.see(.confirmed(meet)) }
        #expect(controller.status.offer == nil)
        #expect(fixture.events.isEmpty)
        try fixture.see(.none)
        try fixture.see(.confirmed(meet))
        controller.respond(to: try #require(controller.status.offer), accept: true)
        #expect(fixture.events.isEmpty)
        try fixture.see(.confirmed(meet))
        #expect(fixture.events == ["start"])
        #expect(controller.status.caption == "Google Meet · Recording all browser sound")
        #expect(controller.status.episode != nil)
        try fixture.see(.none)
        for _ in 0..<3 { try fixture.see(.confirmed(meet)) }
        #expect(controller.status.offer != nil)
        #expect(controller.status.active == nil)
        #expect(fixture.events == ["start", "finish"])
    }

    @Test func noSettingStartsBrowserSound() throws {
        for preference in [MeetingPreference.always, .off] {
            var sounds = 0
            let controller = MeetingController(
                preferences: [.meet: preference, .teams: .always],
                eligible: { true },
                save: { _, _ in },
                renew: { _, _ in
                    sounds += 1
                    return true
                },
                endAudio: {},
                schedulesChecks: false
            )
            #expect(controller.preferences[.meet] != .always)
            controller.set(.always, for: .meet)
            #expect(controller.preferences[.meet] != .always)
            for _ in 0..<3 {
                let check = try #require(controller.beginCheck())
                controller.complete(check, signal: .confirmed(meet))
            }
            #expect(sounds == 0)
            #expect(controller.status.active == nil)
        }
        let fixture = Fixture()
        try fixture.see(.confirmed(meet))
        fixture.controller.set(.always, for: .meet)
        #expect(fixture.controller.preferences[.meet] == .ask)
        try fixture.see(.confirmed(meet))
        #expect(fixture.events.isEmpty)
    }

    @Test func aCallThatEndsStopsTheSoundAndKeepsItOnlyUntilTheLastCheck() throws {
        for ending in [MeetingSignal.none, .uncertain] {
            let fixture = try recording()
            try fixture.see(ending)
            #expect(fixture.events == ["finish"])
            #expect(fixture.controller.status.active == nil)
            let review = try #require(fixture.controller.status.previous)
            #expect(!review.microphoneOnly)
            #expect(review.end == fixture.start.addingTimeInterval(4))
            #expect(fixture.controller.incompleteReviews == [review.id])
            for _ in 0..<3 { try fixture.see(ending) }
            #expect(fixture.events == ["finish"])
        }
    }

    @Test func aPrivacyStopDiscardsTheSound() throws {
        for stop in 0..<3 {
            let fixture = try recording()
            let controller = fixture.controller
            switch stop {
            case 0: controller.suspend()
            case 1: controller.stop(try #require(controller.status.episode))
            default: controller.set(.off, for: .meet)
            }
            #expect(fixture.events == ["discard"])
            #expect(controller.status.active == nil)
            #expect(!controller.incompleteReviews.isEmpty)
        }
    }

    @Test func aDeleteEndsTheBrowserSoundAndForgetsTheReview() throws {
        let fixture = try recording()
        let controller = fixture.controller
        controller.suspend(forget: true)
        #expect(fixture.events == ["discard"])
        #expect(controller.status.previous == nil)
        #expect(controller.incompleteReviews.isEmpty)
        for _ in 0..<3 { try fixture.see(.confirmed(meet)) }
        #expect(fixture.events == ["discard"])
        #expect(controller.status.active == nil)
        #expect(controller.status.offer == nil)
    }

    @Test func aPrivateWindowLeavesOnlyTheMicrophoneForTheRestOfTheCall() throws {
        let fixture = try recording()
        let controller = fixture.controller
        fixture.granted = false
        try fixture.see(.confirmed(meet))
        #expect(fixture.events == ["keep", "discard"])
        #expect(controller.status.caption == "Google Meet · Microphone notes")
        fixture.granted = true
        for _ in 0..<3 { try fixture.see(.confirmed(meet)) }
        #expect(fixture.events == ["keep", "discard"])
        try fixture.see(.none)
        let review = try #require(controller.status.previous)
        #expect(review.soundLost)
        #expect(controller.incompleteReviews == [review.id])
        let refused = Fixture()
        refused.granted = false
        try refused.see(.confirmed(meet))
        refused.controller.respond(to: try #require(refused.controller.status.offer), accept: true)
        for _ in 0..<3 { try refused.see(.confirmed(meet)) }
        try refused.see(.none)
        #expect(refused.events == ["start", "discard"])
        #expect(refused.controller.status.previous?.microphoneOnly == true)
        #expect(refused.ends.count == 1)
    }

    @Test func aMicrophoneEndStaysIncompleteUntilItIsWritten() async throws {
        let fixture = Fixture()
        let controller = fixture.controller
        fixture.granted = false
        try fixture.see(.confirmed(meet))
        controller.respond(to: try #require(controller.status.offer), accept: true)
        for _ in 0..<3 { try fixture.see(.confirmed(meet)) }
        try fixture.see(.none)
        let review = try #require(controller.status.previous)
        #expect(fixture.ends == [fixture.start.addingTimeInterval(5)])
        #expect(review.noticed == fixture.ends[0])
        #expect(controller.incompleteReviews == [review.id])
        fixture.reports[0](true)
        for _ in 0..<500 where !controller.incompleteReviews.isEmpty { await Task.yield() }
        #expect(controller.incompleteReviews.isEmpty)
        controller.suspend()
        #expect(fixture.withdrawn == 0)
    }

    @Test func theOfferSaysWhatIsRecordedBeforeTheYes() {
        let offer = MeetingOffer(id: UUID(), endpoint: meet)
        #expect(offer.explanation.contains("sound from every tab in this browser"))
        #expect(offer.explanation.contains("not only Meet"))
        #expect(offer.explanation.contains("Another call in this browser can keep it going"))
        #expect(offer.menuTitle == "Record All Browser Sound During Call")
        let teams = MeetingOffer(id: UUID(), endpoint: MeetingEndpoint(app: .teams, pid: 1))
        #expect(teams.explanation.contains("add sound from this app"))
        #expect(teams.menuTitle == "Allow This App’s Audio During Call")
    }

    @Test func theReviewSaysOtherTabsMayBeInIt() throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let range = try #require(
            MeetingNotesRange(start: fixture.start, end: fixture.start.addingTimeInterval(20))
        )
        let model = MeetingNotesModel(
            context: fixture.context,
            range: range,
            app: .meet,
            canAccess: { true }
        )
        #expect(model.source.contains("sound from every tab in the browser"))
        #expect(model.source.contains("other tabs, another call"))
        #expect(model.contextText.contains("covers every tab in the browser"))
    }

    enum Heard: CaseIterable, Sendable {
        case nothing, late, lateWords, onlyBeforeAndAfter
    }

    @Test(arguments: Heard.allCases)
    func theReviewSaysWhenNoBrowserSoundWasRecorded(_ heard: Heard) async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let database = fixture.context.database
        let start = fixture.start
        let range = try #require(
            MeetingNotesRange(start: start, end: start.addingTimeInterval(20))
        )
        func clip(_ stream: AudioStream, _ from: Double, _ to: Double) throws {
            try database.audioSegments.insert(
                AudioSegment(
                    stream: stream,
                    file: UUID().uuidString,
                    startedAt: start.addingTimeInterval(from),
                    endedAt: start.addingTimeInterval(to),
                    bytes: 1
                )
            )
        }
        func words(_ stream: AudioStream, _ from: Double, _ text: String) throws {
            try database.transcripts.insert(
                TranscriptRecord(
                    stream: stream,
                    startedAt: start.addingTimeInterval(from),
                    endedAt: start.addingTimeInterval(from + 1),
                    text: text
                )
            )
        }
        try clip(.mic, 2, 6)
        try words(.mic, 3, "Can you hear me?")
        switch heard {
        case .nothing: break
        case .late: try clip(.system, 18, 19.5)
        case .lateWords: try words(.system, 18, "Yes, I can.")
        case .onlyBeforeAndAfter:
            try clip(.system, -9, -5)
            try clip(.system, 25, 28)
        }
        let silent = heard == .nothing || heard == .onlyBeforeAndAfter
        for (app, microphoneOnly, soundLost) in [
            (MeetingApp.meet, false, false), (.meet, false, true), (.meet, true, false),
            (.teams, false, false),
        ] {
            let model = MeetingNotesModel(
                context: fixture.context,
                range: range,
                app: app,
                microphoneOnly: microphoneOnly,
                soundLost: soundLost,
                isIncomplete: { soundLost },
                canAccess: { true }
            )
            model.refresh()
            for _ in 0..<500 where model.loading { try await Task.sleep(for: .milliseconds(10)) }
            #expect(!model.loading)
            let warns = silent && app == .meet && !microphoneOnly
            #expect(model.missesSound == warns)
            #expect(model.warnings.contains(MeetingNotesModel.silentNote) == warns)
            #expect(model.contextText.contains(MeetingNotesModel.silentNote) == warns)
            #expect(model.warnings.contains(model.gap) == soundLost)
            #expect(model.warnings.count == (warns ? 1 : 0) + (soundLost ? 1 : 0))
            if soundLost { #expect(model.contextText.hasSuffix(model.gap)) }
        }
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
        #expect(!whole.coverageIncomplete)
        #expect(whole.contextText.contains("Use only microphone transcript"))
        #expect(!whole.contextText.contains(MeetingNotesModel.incompleteNote))
        try insert(.mic, 21.5, 22, "Talking after the call.")
        #expect(try await !review().coverageIncomplete)
        try insert(.mic, late ? 20.2 : 19, late ? 20.8 : 21, "Thanks, goodbye.")
        let cut = try await review()
        #expect(cut.lines.count == 1)
        #expect(cut.coverageIncomplete)
        #expect(cut.contextText.hasSuffix(MeetingNotesModel.incompleteNote))
    }
}
