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

    private enum Page: Equatable {
        case found(String), same, unclear, unreadable
    }

    private final class Browser: @unchecked Sendable {
        let origin = ContinuousClock.Instant.now
        var second = 0
        var page = Page.same
        var access: MeetingAccess? = MeetingAccess(exclusions: .defaults, hidden: ShareFilter())
        var known = [String?]()
        var holdsLooks = false
        var waiting: [@Sendable () -> Void] = []
        lazy var call = MeetCall(
            now: { [unowned self] in origin + .seconds(second) },
            find: { [unowned self] _, _ in
                known.append(nil)
                guard case .found(let room) = page else { return nil }
                return MeetPage(room: room) { [unowned self] in
                    known.append(room)
                    return switch page {
                    case .same: .open
                    case .found(let shown): shown == room ? .open : .gone
                    case .unclear: .gone
                    case .unreadable: .unreadable
                    }
                }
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
            _ page: Page = .same,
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

    private let a = Page.found("aaa-aaaa-aaa")
    private let b = Page.found("bbb-bbbb-bbb")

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
        #expect(browser.check(chrome, [10], at: 8, a).call != nil)
        #expect(browser.check(chrome, [10], at: 10, a).call != nil)
        #expect(browser.check(chrome, [10], at: 12, a).call == nil)
    }

    @Test func anotherRoomIsAnotherCall() throws {
        let browser = Browser()
        let first = try #require(browser.check(chrome, [10], at: 0, a).call)
        #expect(browser.check(chrome, [10], at: 1, a).call == first)
        browser.second = 2
        browser.page = b
        func next() -> MeetingEndpoint? {
            browser.call.check(chrome, connected: [10]) { browser.access }.call
        }
        #expect(next() == first)
        #expect(next() == nil)
        let second = try #require(next())
        #expect(second != first && second.pid == first.pid)
        #expect(browser.check(chrome, [10], at: 4, .unclear).call == nil)
        #expect(browser.check(chrome, [10], at: 7, a).call == first)
    }

    @Test func aPageThatCannotBeReadEndsTheCallAfterAFewSeconds() {
        for source in [chrome, safari] {
            let browser = Browser()
            #expect(browser.check(source, [10], at: 0, a).call != nil)
            #expect(browser.check(source, [10], at: 1, a).call != nil)
            for second in 2..<7 {
                #expect(browser.check(source, [10], at: second, .unreadable).call != nil)
            }
            #expect(browser.check(source, [10], at: 7, .unreadable).call == nil)
            #expect(browser.check(source, [10], at: 8, a).call == nil)
            let brief = Browser()
            #expect(brief.check(source, [10], at: 0, a).call != nil)
            for second in 1..<30 {
                let page = second % 3 == 0 ? a : .unreadable
                #expect(brief.check(source, [10], at: second, page).call != nil)
            }
        }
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

    private func exclusions(apps: Set<String> = [], hosts: [String] = []) -> ExclusionList {
        ExclusionList(bundleIDs: apps, hosts: hosts, privateWindowMarkers: ["Incognito"])
    }

    private var leftOut: [MeetingAccess?] {
        let chromeID = MeetBrowser.chrome.rawValue
        return [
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
    }

    @Test func aHiddenBrowserOrSiteIsNeverRead() {
        for access in leftOut {
            let browser = Browser()
            browser.access = access
            for second in 0..<8 {
                #expect(browser.check(chrome, [10], at: second, a) == MeetCheck())
            }
            #expect(browser.check(nil, [10], at: 8) == MeetCheck())
            #expect(browser.known.isEmpty)
        }
        let other = MeetingAccess(
            exclusions: exclusions(apps: ["com.apple.Safari"], hosts: ["bank.example"]),
            hidden: ShareFilter()
        )
        #expect(other.offersMeet(in: .chrome))
        #expect(!other.offersMeet(in: .safari))
    }

    @Test func hidingTheBrowserDuringACallStopsTheReadingButNotTheCall() throws {
        for access in leftOut {
            let browser = Browser()
            let call = try #require(browser.check(chrome, [10], at: 0, a).call)
            let looks = browser.known.count
            browser.access = access
            for second in 1..<40 {
                #expect(
                    browser.check(chrome, [10], at: second, b)
                        == MeetCheck(call: call, isHidden: true)
                )
            }
            #expect(browser.known.count == looks)
            browser.access = MeetingAccess(exclusions: .defaults, hidden: ShareFilter())
            #expect(browser.check(chrome, [10], at: 40, a).call == call)
            #expect(browser.known.count == looks + 1)
            browser.access = access
            #expect(browser.check(chrome, [10], at: 41, b).isHidden)
            browser.access = MeetingAccess(exclusions: .defaults, hidden: ShareFilter())
            #expect(browser.check(chrome, [10], at: 42, b).call != call)
        }
    }

    @Test func aHiddenCallEndsAtItsFirstGap() throws {
        let other = MeetSource(browser: .chrome, pid: 10, audio: 12)
        for gap in 0..<4 {
            let browser = Browser()
            let source = gap == 3 ? safari : chrome
            #expect(browser.check(source, [10], at: 0, a).call != nil)
            browser.access = nil
            #expect(browser.check(source, [10], at: 1).isHidden)
            switch gap {
            case 0, 3: #expect(browser.check(nil, [10], at: 2, playing: [10, 20]) == MeetCheck())
            case 1: #expect(browser.check(source, [], at: 2) == MeetCheck())
            default: #expect(browser.check(other, [10], at: 2) == MeetCheck())
            }
            #expect(browser.check(source, [10], at: 3) == MeetCheck())
            #expect(browser.check(source, [10], at: 4) == MeetCheck())
        }
        let stopped = Browser()
        #expect(stopped.check(chrome, [10], at: 0, a).call != nil)
        stopped.access = nil
        #expect(stopped.check(chrome, [10], at: 3) == MeetCheck())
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
            hidden: Bool = false,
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
                        call: calls.next().map { MeetingEndpoint(app: .meet, pid: $0, call: 3) },
                        isHidden: hidden
                    )
                )
            }).read(enabled: [.meet])
        }
        #expect(read(live: 10) == .confirmed(room))
        #expect(read(live: 10, hidden: true) == .possible(room))
        #expect(read(live: nil, hidden: true) == .uncertain)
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

    @Test func aMeetCallTakesItsBundleFromAKnownBrowser() {
        #expect(MeetingEndpoint(app: .meet, pid: getpid()).bundleID == nil)
        #expect(MeetingEndpoint(app: .teams, pid: 1).bundleID == "com.microsoft.teams2")
    }

    @MainActor
    @Test func theSettingsFileDecidesBeforeEachBrowserSound() throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let settings = fixture.context.dataDirectory.appendingPathComponent("config.json")
        let meet = MeetingEndpoint(app: .meet, pid: 10)
        func source(_ bundleID: String? = "com.google.Chrome") -> String? {
            MeetingAccess.soundSource(of: meet, bundleID: bundleID, in: fixture.context)
        }
        func write(_ text: String) throws { try Data(text.utf8).write(to: settings) }
        try write(#"{"claudeHiddenHosts":["example.com"]}"#)
        #expect(source() == "com.google.Chrome")
        #expect(source("com.apple.Safari") == "com.apple.Safari")
        #expect(source("com.brave.Browser") == nil)
        #expect(source(nil) == nil)
        for hidden in [
            #"{"claudeHiddenBundleIDs":["com.google.Chrome"]}"#,
            #"{"claudeHiddenHosts":["meet.google.com"]}"#, "{",
        ] {
            try write(hidden)
            #expect(source() == nil)
            try write("{}")
            #expect(source() == "com.google.Chrome")
        }
        let defaults = ExclusionList.defaults
        fixture.context.exclusions.replace(
            bundleIDs: defaults.bundleIDs.union(["com.google.Chrome"]),
            hosts: defaults.hosts
        )
        #expect(source() == nil)
        fixture.context.exclusions.replace(
            bundleIDs: defaults.bundleIDs,
            hosts: defaults.hosts + ["meet.google.com"]
        )
        #expect(source() == nil)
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
        var turnedOff = false
        var granted = true
        var hears = true
        var starts = [Date]()
        var events = [String]()
        var ends = [Date]()
        var reports = [@Sendable (Bool) -> Void]()
        var withdrawn = 0
        var preferences: [MeetingApp: MeetingPreference] = [.meet: .ask]
        lazy var controller = MeetingController(
            preferences: preferences,
            eligible: { true },
            micAvailable: { [unowned self] in microphone },
            micTurnedOff: { [unowned self] in turnedOff },
            save: { _, _ in },
            addsSound: { [unowned self] _ in hears },
            renew: { [unowned self] _, continuing in
                events.append(continuing ? "keep" : "start")
                return granted
            },
            endAudio: { [unowned self] in events.append("discard") },
            finishAudio: { [unowned self] _ in
                events.append("finish")
                return { [unowned self] in events.append("withdraw") }
            },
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
        #expect(
            controller.status.caption
                == "Google Meet · Other people not recorded for the rest of this call"
        )
        fixture.granted = true
        for _ in 0..<60 { try fixture.see(.confirmed(meet)) }
        #expect(fixture.events == ["keep", "discard"])
        #expect(
            controller.status.caption
                == "Google Meet · Other people not recorded for the rest of this call"
        )
        try fixture.see(.none)
        #expect(!controller.status.soundStopped)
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

    @Test(.timeLimit(.minutes(5)))
    func aMicrophoneEndStaysIncompleteUntilItIsWritten() async throws {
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
        #expect(fixture.starts == [review.start])
        #expect(controller.incompleteReviews == [review.id])
        fixture.reports[0](true)
        while !controller.incompleteReviews.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.incompleteReviews.isEmpty)
        controller.suspend()
        #expect(fixture.withdrawn == 0)
    }

    @Test func aYesOrSkipBelongsToOneRoom() throws {
        let first = MeetingEndpoint(app: .meet, pid: 10, call: 1)
        let second = MeetingEndpoint(app: .meet, pid: 10, call: 2)
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.confirmed(first))
        controller.respond(to: try #require(controller.status.offer), accept: true)
        for _ in 0..<3 { try fixture.see(.confirmed(first)) }
        #expect(controller.status.active == first)
        #expect(fixture.events == ["start", "keep", "keep"])
        try fixture.see(.confirmed(second))
        #expect(fixture.events == ["start", "keep", "keep", "finish"])
        let review = try #require(controller.status.previous)
        #expect(review.end.timeIntervalSince(review.start) == 2)
        #expect(controller.status.active == nil)
        let offer = try #require(controller.status.offer)
        #expect(offer.endpoint == second)
        controller.respond(to: offer, accept: false)
        try fixture.see(.uncertain)
        for signal in [MeetingSignal.confirmed(second), .confirmed(first), .confirmed(second)] {
            try fixture.see(signal)
            #expect(controller.status.offer == nil)
        }
        #expect(controller.status.active == nil)
        #expect(controller.status.previous == review)
        #expect(fixture.events == ["start", "keep", "keep", "finish"])
    }

    @Test func aStoppedCallIsNotOfferedAgainAfterAGap() throws {
        let room = MeetingEndpoint(app: .meet, pid: 10, call: 1)
        let another = MeetingEndpoint(app: .meet, pid: 10, call: 2)
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.confirmed(room))
        controller.respond(to: try #require(controller.status.offer), accept: true)
        for _ in 0..<2 { try fixture.see(.confirmed(room)) }
        controller.stop(try #require(controller.status.episode))
        #expect(fixture.events == ["start", "keep", "discard"])
        try fixture.see(.uncertain)
        for _ in 0..<2 { try fixture.see(.confirmed(room)) }
        #expect(controller.status.offer == nil)
        try fixture.see(.confirmed(another))
        #expect(controller.status.offer?.endpoint == another)
        try fixture.see(.confirmed(room))
        #expect(controller.status.offer == nil)
        try fixture.see(.none)
        try fixture.see(.confirmed(room))
        #expect(controller.status.offer?.endpoint == room)
        #expect(fixture.events == ["start", "keep", "discard"])
    }

    @Test(arguments: [false, true], [false, true])
    func hidingRightAfterTheYesKeepsTheSoundOff(checkWasRunning: Bool, sameRoom: Bool) throws {
        let room = MeetingEndpoint(app: .meet, pid: 10, call: 1)
        let another = MeetingEndpoint(app: .meet, pid: 10, call: 2)
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.confirmed(room))
        let offer = try #require(controller.status.offer)
        if checkWasRunning {
            let check = try #require(controller.beginCheck())
            controller.respond(to: offer, accept: true)
            fixture.hears = false
            controller.complete(check, signal: .possible(room))
        } else {
            controller.respond(to: offer, accept: true)
            fixture.hears = false
            try fixture.see(.possible(room))
        }
        fixture.hears = true
        for _ in 0..<3 { try fixture.see(.confirmed(room)) }
        #expect(fixture.events.isEmpty)
        #expect(controller.status.active == room)
        #expect(controller.status.microphoneOnly)
        try fixture.see(sameRoom ? .none : .confirmed(another))
        #expect(controller.status.active == nil)
        #expect(controller.status.previous?.microphoneOnly == true)
        try fixture.see(.confirmed(sameRoom ? room : another))
        #expect(fixture.events.isEmpty)
        controller.respond(to: try #require(controller.status.offer), accept: true)
        try fixture.see(.confirmed(sameRoom ? room : another))
        #expect(fixture.events == ["start"])
    }

    @Test func aHiddenCallDoesNotSilenceAnotherAppsCall() throws {
        let teams = MeetingEndpoint(app: .teams, pid: 11)
        let fixture = Fixture()
        fixture.preferences[.teams] = .always
        let controller = fixture.controller
        try fixture.see(.confirmed(meet))
        let offer = try #require(controller.status.offer)
        let check = try #require(controller.beginCheck())
        controller.respond(to: offer, accept: true)
        controller.complete(check, signal: .possible(meet))
        try fixture.see(.confirmed(teams))
        #expect(controller.status.active == teams)
        #expect(!controller.status.microphoneOnly)
        #expect(fixture.events == ["start"])
    }

    @Test func aHideThatEndsBeforeTheNotesBeginDoesNotSilenceTheNextCall() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.confirmed(meet))
        let offer = try #require(controller.status.offer)
        let check = try #require(controller.beginCheck())
        controller.respond(to: offer, accept: true)
        controller.complete(check, signal: .possible(meet))
        try fixture.see(.none)
        #expect(controller.status.active == nil)
        try fixture.see(.confirmed(meet))
        controller.respond(to: try #require(controller.status.offer), accept: true)
        try fixture.see(.confirmed(meet))
        #expect(fixture.events == ["start"])
        #expect(!controller.status.microphoneOnly)
    }

    @Test func hidingTheBrowserDuringTheCallLeavesOnlyTheMicrophone() throws {
        let fixture = try recording()
        let controller = fixture.controller
        let episode = controller.status.episode
        fixture.hears = false
        try fixture.see(.possible(meet))
        #expect(fixture.events == ["discard"])
        #expect(controller.status.active == meet)
        #expect(controller.status.episode == episode)
        #expect(
            controller.status.caption
                == "Google Meet · Other people not recorded for the rest of this call"
        )
        for _ in 0..<10 { try fixture.see(.possible(meet)) }
        fixture.hears = true
        for _ in 0..<3 { try fixture.see(.confirmed(meet)) }
        #expect(fixture.events == ["discard"])
        #expect(controller.status.active == meet)
        try fixture.see(.none)
        #expect(fixture.events == ["discard"])
        let review = try #require(controller.status.previous)
        #expect(review.soundLost)
        #expect(!review.microphoneOnly)
        #expect(controller.incompleteReviews == [review.id])
    }

    @Test func soundIsDroppedWhenTheCallEndsWhileItIsHidden() throws {
        for ending in 0..<3 {
            let fixture = try recording()
            fixture.hears = false
            switch ending {
            case 0: try fixture.see(.none)
            case 1: try fixture.see(.uncertain)
            default:
                fixture.microphone = false
                try fixture.see(.possible(meet))
            }
            #expect(fixture.events == ["discard"])
            #expect(fixture.controller.status.active == nil)
            #expect(fixture.controller.incompleteReviews.count == 1)
        }
    }

    @Test func aHiddenBrowserGetsNoOfferAndLosesAnOpenOne() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        for _ in 0..<3 { try fixture.see(.possible(meet)) }
        #expect(controller.status.offer == nil)
        try fixture.see(.none)
        try fixture.see(.confirmed(meet))
        #expect(controller.status.offer != nil)
        try fixture.see(.possible(meet))
        #expect(controller.status.offer == nil)
        #expect(controller.status.active == nil)
        #expect(fixture.events.isEmpty)
    }

    @Test func anOfferWithoutBrowserSoundSaysSo() throws {
        let fixture = Fixture()
        fixture.hears = false
        try fixture.see(.confirmed(meet))
        let offer = try #require(fixture.controller.status.offer)
        #expect(offer.menuTitle == "Use My Microphone Only")
        #expect(offer.explanation.contains("Google Meet’s sound stays off"))
        fixture.hears = true
        fixture.controller.respond(to: offer, accept: true)
        for _ in 0..<2 { try fixture.see(.confirmed(meet)) }
        #expect(!fixture.events.contains("start"))
        #expect(fixture.controller.status.microphoneOnly)
    }

    @Test func withTheMicrophoneOffOnlyBrowserSoundIsOffered() throws {
        let silent = Fixture()
        silent.microphone = false
        silent.turnedOff = true
        silent.hears = false
        try silent.see(.confirmed(meet))
        #expect(silent.controller.status.offer == nil)
        silent.microphone = true
        silent.turnedOff = false
        try silent.see(.confirmed(meet))
        #expect(silent.controller.status.offer?.addsSound == false)
        silent.microphone = false
        silent.turnedOff = true
        try silent.see(.confirmed(meet))
        #expect(silent.controller.status.offer == nil)

        let heard = Fixture()
        heard.microphone = false
        heard.turnedOff = true
        try heard.see(.confirmed(meet))
        let offer = try #require(heard.controller.status.offer)
        #expect(offer.addsSound && offer.explanation.contains("unless the microphone is off"))
        try heard.see(.confirmed(meet))
        #expect(heard.controller.status.offer == offer)
        heard.controller.respond(to: offer, accept: true)
        for _ in 0..<2 { try heard.see(.confirmed(meet)) }
        #expect(heard.events == ["start", "keep"])
        #expect(!heard.controller.status.microphoneOnly)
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

    @Test(.timeLimit(.minutes(5)), arguments: Heard.allCases)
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
            while model.loading { try await Task.sleep(for: .milliseconds(10)) }
            let warns = silent && app == .meet && !microphoneOnly
            #expect(model.missesSound == warns)
            #expect(model.warnings.contains(MeetingNotesModel.silentNote) == warns)
            #expect(model.contextText.contains(MeetingNotesModel.silentNote) == warns)
            #expect(model.warnings.contains(model.gap) == soundLost)
            #expect(model.warnings.count == (warns ? 1 : 0) + (soundLost ? 1 : 0))
            if soundLost { #expect(model.contextText.hasSuffix(model.gap)) }
        }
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
