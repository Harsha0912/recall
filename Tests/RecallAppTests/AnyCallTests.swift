import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallApp

private let chrome = CallSource(
    pid: 10,
    bundleID: "com.google.Chrome",
    name: "Google Chrome",
    isBrowser: true
)
private let slack = CallSource(pid: 20, bundleID: "com.example.chat", name: "Example Chat")

struct AnyCallTrackerTests {
    private final class Line {
        var tracker = AnyCallTracker()
        let origin = ContinuousClock.Instant.now
        var second = 0

        @discardableResult
        func see(
            _ users: [CallSoundUser]?,
            connected: Set<Int32> = [],
            isKnownCall: Bool = false,
            refused: [MeetingEndpoint] = [],
            knownAppListens: Bool = false,
            claimed: CallSource? = nil,
            room: Int? = nil,
            accepted: MeetingEndpoint? = nil,
            interrupted: MeetingEndpoint? = nil,
            leftOut: CallSource? = nil,
            for seconds: Int = 1
        ) -> MeetingSignal {
            var answer = MeetingSignal.none
            for _ in 0..<seconds {
                second += 1
                answer = tracker.check(
                    users,
                    connected: connected,
                    isKnownCall: isKnownCall,
                    knownAppListens: knownAppListens,
                    claimed: claimed,
                    room: room,
                    accepted: accepted,
                    refused: refused,
                    interrupted: interrupted,
                    mayAsk: { $0 != leftOut },
                    now: origin.advanced(by: .seconds(second))
                )
            }
            return answer
        }
    }

    private func user(_ source: CallSource, _ input: Bool, _ output: Bool) -> [CallSoundUser] {
        [CallSoundUser(source: source, input: input, output: output)]
    }

    private func call(_ signal: MeetingSignal) -> MeetingEndpoint? {
        guard case .confirmed(let endpoint) = signal else { return nil }
        return endpoint
    }

    @Test(arguments: [chrome, slack])
    func microphoneAndSoundForFiveSecondsIsACall(_ source: CallSource) {
        let line = Line()
        #expect(line.see(user(source, true, true), for: 5) == .none)
        let found = call(line.see(user(source, true, true)))
        #expect(found?.source == source)
        #expect(found?.app == .other)
        #expect(call(line.see(user(source, true, true), for: 600)) == found)
    }

    @Test func oneOfTheTwoAloneIsNoCall() {
        for (input, output) in [(true, false), (false, true), (false, false)] {
            #expect(Line().see(user(chrome, input, output), for: 120) == .none)
        }
    }

    @Test func twoProcessesOfOneAppCountTogether() {
        let line = Line()
        let both = user(chrome, true, false) + user(chrome, false, true)
        #expect(call(line.see(both, for: 6))?.source == chrome)
    }

    @Test func microphoneInOneAppAndSoundInAnotherIsNoCall() {
        let line = Line()
        #expect(line.see(user(chrome, true, false) + user(slack, false, true), for: 60) == .none)
    }

    @Test func aShortSoundBesideDictationIsNoCall() {
        let line = Line()
        for _ in 0..<10 {
            #expect(line.see(user(chrome, true, true), for: 2) == .none)
            #expect(line.see(user(chrome, true, false), for: 5) == .none)
        }
    }

    @Test func mutingAndUnmutingStaysTheSameCallWhileConnected() {
        let line = Line()
        let found = call(line.see(user(chrome, true, true), connected: [10], for: 6))
        #expect(found != nil)
        #expect(call(line.see(user(chrome, false, true), connected: [10], for: 118)) == found)
        #expect(call(line.see(user(chrome, true, true), connected: [10])) == found)
    }

    @Test func aLostConnectionEndsTheCallWhileAVideoPlays() {
        let line = Line()
        line.see(user(chrome, true, true), connected: [10], for: 20)
        #expect(line.see(user(chrome, false, true), for: 2) == .none)
        #expect(line.see(user(chrome, false, true), for: 60) == .none)
    }

    @Test func withoutAConnectionSignMutingLastsTwoMinutes() {
        let line = Line()
        let found = call(line.see(user(slack, true, true), for: 6))
        #expect(call(line.see(user(slack, false, true), for: 119)) == found)
        #expect(line.see(user(slack, false, true)) == .none)
    }

    @Test func anAppThatStopsBothEndsTheCallAfterAShortGap() {
        let line = Line()
        let found = call(line.see(user(slack, true, true), for: 6))
        #expect(call(line.see([], for: 4)) == found)
        #expect(call(line.see(user(slack, true, true))) == found)
        #expect(line.see([], for: 5) == .none)
    }

    @Test func aMicrophoneThatStaysOpenAfterTheCallIsNotANewCall() {
        let line = Line()
        let found = call(line.see(user(chrome, true, true), connected: [10], for: 10))
        #expect(call(line.see(user(chrome, true, true))) == found)
        #expect(line.see(user(chrome, true, true)) == .none)
        #expect(line.see(user(chrome, true, true), for: 60) == .none)
        let next = call(line.see(user(chrome, true, true), connected: [10], for: 6))
        #expect(next != nil && next != found)
        #expect(line.see(user(chrome, true, true), for: 5) == .none)
        line.see([], for: 1)
        #expect(call(line.see(user(chrome, true, true), for: 6)) != nil)
    }

    @Test func joiningAgainIsAnotherCall() {
        let line = Line()
        let first = call(line.see(user(slack, true, true), for: 6))
        line.see([], for: 11)
        let second = call(line.see(user(slack, true, true), for: 6))
        #expect(first != nil && second != nil && first != second)
    }

    @Test func aSecondAppDoesNotTakeOverARunningCall() {
        let line = Line()
        let found = call(line.see(user(chrome, true, true), for: 6))
        let both = user(chrome, true, true) + user(slack, true, true)
        #expect(call(line.see(both, for: 60)) == found)
    }

    @Test func aSkippedCallHidesNoOtherAppAndIsNotAskedAboutAgain() throws {
        let line = Line()
        let first = try #require(call(line.see(user(chrome, true, true), for: 6)))
        #expect(line.see(user(chrome, true, true), refused: [first]) == .none)
        #expect(line.see(user(chrome, true, true), for: 60) == .none)
        let both = user(chrome, true, true) + user(slack, true, true)
        let second = try #require(call(line.see(both, for: 6)))
        #expect(second.source == slack)
        #expect(call(line.see(both, for: 60)) == second)
        line.see(user(slack, true, true), for: 6)
        line.see([], for: 11)
        #expect(call(line.see(user(chrome, true, true), for: 6))?.source == chrome)
    }

    @Test func aKnownCallIsNotInterrupted() {
        let line = Line()
        #expect(line.see(user(chrome, true, true), isKnownCall: true, for: 60) == .none)
        #expect(call(line.see(user(chrome, true, true))) != nil)
    }

    @Test func aMomentWithoutAnAnswerKeepsTheCallButNotForLong() {
        let line = Line()
        let found = call(line.see(user(chrome, true, true), for: 6))
        #expect(call(line.see(nil, for: 4)) == found)
        #expect(call(line.see(user(chrome, true, true))) == found)
        #expect(line.see(nil, for: 5) == .uncertain)
        #expect(Line().see(nil, for: 60) == .uncertain)
    }

    @Test func afterALockAnOpenCallIsAskedAboutAgainButASkippedOneIsNot() throws {
        let line = Line()
        let found = try #require(call(line.see(user(chrome, true, true), for: 6)))
        line.second += 300
        #expect(line.see(user(chrome, true, true), for: 5) == .none)
        let again = try #require(call(line.see(user(chrome, true, true))))
        #expect(again != found)
        #expect(line.see(user(chrome, true, true), refused: [again]) == .none)
        line.second += 300
        #expect(line.see(user(chrome, true, true), for: 60) == .none)
        line.second += 700
        #expect(call(line.see(user(chrome, true, true), for: 7)) != nil)
    }

    @Test func unmutingLateInAnUnbrokenCallAsksNothing() {
        let line = Line()
        let found = call(line.see(user(chrome, true, true), connected: [10], for: 6))
        for _ in 0..<5 {
            #expect(call(line.see(user(chrome, false, true), connected: [10], for: 900)) == found)
            #expect(call(line.see(user(chrome, true, true), connected: [10], for: 5)) == found)
        }
    }

    @Test func aMicrophoneThatComesBackAfterLongAndABreakNeedsANewAnswer() {
        let line = Line()
        let found = call(line.see(user(chrome, true, true), connected: [10], for: 6))
        #expect(call(line.see(user(chrome, false, true), connected: [10], for: 100)) == found)
        #expect(call(line.see([], connected: [10], for: 6)) == found)
        #expect(call(line.see(user(chrome, false, true), connected: [10], for: 100)) == found)
        #expect(line.see(user(chrome, true, true), connected: [10]) == .none)
        let next = call(line.see(user(chrome, true, true), connected: [10], for: 6))
        #expect(next != nil && next != found)
    }

    @Test func aShortLockAsksAgainAndASkipJustBeforeItIsKept() throws {
        let line = Line()
        let found = try #require(call(line.see(user(chrome, true, true), for: 6)))
        line.second += 3
        #expect(line.see(user(chrome, true, true), interrupted: found) == .none)
        let next = try #require(call(line.see(user(chrome, true, true), for: 5)))
        #expect(next != found)
        line.second += 60
        #expect(line.see(user(chrome, true, true), refused: [next], for: 60) == .none)
    }

    @Test func aKnownAppWithTheMicrophoneNeverMakesTheQuestionFlash() {
        let line = Line()
        for _ in 0..<60 {
            let seen = line.see(user(chrome, false, true), connected: [10], knownAppListens: true)
            #expect(seen == .none)
        }
        #expect(call(line.see(user(chrome, true, true), knownAppListens: true, for: 6)) != nil)
    }

    @Test func aShortConnectionLossDoesNotBringASkippedCallBack() throws {
        let line = Line()
        let users = user(chrome, true, true)
        let found = try #require(call(line.see(users, connected: [10], for: 6)))
        line.see(users, connected: [10], refused: [found])
        #expect(line.see(users, for: 9) == .none)
        #expect(line.see(users, connected: [10], for: 60) == .none)
    }

    @Test func aSkippedCallDoesNotBlockTheBrowserForever() throws {
        let line = Line()
        let users = user(chrome, true, true)
        let found = try #require(call(line.see(users, connected: [10], for: 6)))
        line.see(users, connected: [10], refused: [found])
        #expect(line.see([], connected: [10], for: 600) == .none)
        #expect(call(line.see(users, connected: [10], for: 6)) != nil)
    }

    @Test func aNewCallSoonAfterASkippedOneIsAskedAbout() throws {
        let line = Line()
        let users = user(chrome, true, true)
        let found = try #require(call(line.see(users, connected: [10], for: 6)))
        line.see(users, connected: [10], refused: [found])
        line.see([], for: 10)
        #expect(call(line.see(users, connected: [10], for: 6)) != nil)
    }

    @Test func anOldSkipDoesNotCountForALaterGoogleMeetCall() throws {
        let line = Line()
        let users = user(chrome, true, true)
        let found = try #require(call(line.see(users, for: 6)))
        line.see(users, refused: [found], for: 480)
        #expect(line.see(users, isKnownCall: true, claimed: chrome, room: 3) == .none)
        #expect(!line.tracker.wasSkipped(10))
        let same = Line()
        let first = try #require(call(same.see(users, for: 6)))
        same.see(users, isKnownCall: true, refused: [first], claimed: chrome, room: 3, for: 300)
        #expect(same.tracker.wasSkipped(10))
        same.see(users, isKnownCall: true, claimed: chrome, room: 4)
        #expect(!same.tracker.wasSkipped(10))
    }

    @Test func aSkippedGoogleMeetCallsOwnOfferIsHeldBack() {
        let meet = MeetingEndpoint(app: .meet, pid: 10, call: 3)
        let signal = MeetingSignal.confirmed(meet)
        #expect(AnyCall.afterSkip(true, signal, accepted: nil) == .none)
        #expect(AnyCall.afterSkip(true, signal, accepted: meet) == signal)
        #expect(AnyCall.afterSkip(false, signal, accepted: nil) == signal)
    }

    @Test func anAppLeftOutDuringItsCallEndsAtOnce() {
        let line = Line()
        #expect(call(line.see(user(chrome, true, true), connected: [10], for: 6)) != nil)
        #expect(line.see([], connected: [10], leftOut: chrome) == .none)
    }

    @Test func aSkipCountsForTheGoogleMeetCallBehindIt() throws {
        let line = Line()
        let users = user(chrome, true, true)
        let found = try #require(call(line.see(users, for: 6)))
        line.see(users, refused: [found], claimed: chrome)
        #expect(line.tracker.wasSkipped(10))
        let other = Line()
        let open = try #require(call(other.see(users, for: 6)))
        #expect(other.see(users, claimed: chrome) == .none)
        #expect(!other.tracker.wasSkipped(10))
        #expect(other.see(users, for: 60) == .none)
        let accepted = Line()
        #expect(call(accepted.see(users, for: 6)) == open)
        #expect(call(accepted.see(users, claimed: chrome, accepted: open)) == open)
    }

    @Test func anotherTabsConnectionDoesNotKeepACallForever() {
        let line = Line()
        let found = call(line.see(user(chrome, true, true), connected: [10], for: 6))
        #expect(call(line.see(user(chrome, false, true), connected: [10], for: 7199)) == found)
        #expect(line.see(user(chrome, false, true), connected: [10]) == .none)
        let quiet = Line()
        let other = call(quiet.see(user(chrome, true, true), connected: [10], for: 6))
        #expect(call(quiet.see([], connected: [10], for: 1799)) == other)
        #expect(quiet.see([], connected: [10]) == .none)
    }

    @Test func aKnownAppThatTakesTheMicrophoneEndsAnAbandonedCall() {
        let line = Line()
        let found = call(line.see(user(slack, true, true), for: 6))
        #expect(call(line.see(user(slack, true, true), knownAppListens: true, for: 60)) == found)
        #expect(line.see(user(slack, false, true), knownAppListens: true) == .none)
    }

    @Test func aGoogleMeetCallWithItsOwnOfferIsNotAskedAboutTwice() {
        let line = Line()
        line.see(user(chrome, true, true), isKnownCall: true, claimed: chrome, for: 30)
        #expect(line.see(user(chrome, true, true), for: 60) == .none)
        line.see([], for: 6)
        #expect(call(line.see(user(chrome, true, true), for: 6)) != nil)
    }

    @Test func aSkippedCallStaysSkippedThroughMuting() throws {
        let line = Line()
        let found = try #require(call(line.see(user(slack, true, true), for: 6)))
        line.see(user(slack, true, true), refused: [found])
        line.see(user(slack, false, true), for: 599)
        #expect(line.see(user(slack, true, true), for: 60) == .none)
    }

    @Test func aLiveConnectionNeedsOnlyOneOfTheTwo() {
        for (input, output, isCall) in [
            (true, false, true), (false, true, true), (false, false, false),
        ] {
            let line = Line()
            let users = user(chrome, input, output)
            #expect((call(line.see(users, connected: [10], for: 6)) != nil) == isCall)
        }
    }

    @Test func aCallThatWasSilentForLongCanStartAgain() {
        let line = Line()
        let found = call(line.see(user(slack, true, true), for: 6))
        #expect(call(line.see(user(slack, true, false), for: 299)) == found)
        #expect(line.see(user(slack, true, false)) == .none)
        let next = call(line.see(user(slack, true, true), for: 6))
        #expect(next != nil && next != found)
    }
}

struct AnyCallOwnerTests {
    private let apps = [
        AnyCall.Running(
            pid: 10,
            bundleID: "com.google.Chrome",
            name: "Google Chrome",
            path: "/Applications/Google Chrome.app"
        ),
        AnyCall.Running(
            pid: 20,
            bundleID: "com.example.chat",
            name: "Example Chat",
            path: "/Applications/Example Chat.app"
        ),
        AnyCall.Running(
            pid: 30,
            bundleID: "com.apple.Safari",
            name: "Safari",
            path: "/System/Applications/Safari.app"
        ),
    ]

    private func owner(
        _ pid: Int32,
        _ bundle: String?,
        _ path: String,
        among apps: [AnyCall.Running]? = nil,
        parents: [Int32: Int32] = [:],
        responsible: [Int32: Int32] = [:]
    ) -> Int32? {
        AnyCall.owner(
            of: pid,
            bundle: bundle,
            path: path,
            among: apps ?? self.apps,
            parent: { parents[$0] },
            responsible: { responsible[$0] }
        )?.pid
    }

    @Test func aHelperBelongsToTheAppAroundIt() {
        let helper =
            "/Applications/Google Chrome.app/Contents/Helpers/Helper.app/Contents/MacOS/Helper"
        #expect(owner(11, "com.google.Chrome.helper", helper) == 10)
        #expect(owner(10, "com.google.Chrome", "/Applications/Google Chrome.app/x") == 10)
    }

    @Test func aWebKitProcessBelongsToTheAppMacOSNames() {
        let kit = "com.apple.WebKit.GPU"
        #expect(owner(31, kit, "/System/GPU", responsible: [31: 30]) == 30)
        #expect(owner(31, kit, "/System/GPU", responsible: [31: 20]) == 20)
        #expect(owner(31, kit, "/System/GPU", responsible: [31: 99]) == nil)
        #expect(owner(31, kit, "/System/GPU") == nil)
    }

    @Test func aProgramOutsideEveryAppIsLeftOut() {
        #expect(owner(9, "com.apple.replayd", "/usr/libexec/replayd") == nil)
        #expect(owner(9, "com.example", "/Applications/Google Chrome.app.other/x") == nil)
        #expect(owner(9, nil, "/usr/local/bin/tool") == nil)
    }

    @Test func twoCopiesOfOneAppNeedTheRightParent() {
        let second = AnyCall.Running(
            pid: 12,
            bundleID: "com.google.Chrome",
            name: "Google Chrome",
            path: "/Applications/Google Chrome.app"
        )
        let helper = "/Applications/Google Chrome.app/Contents/Helpers/Helper"
        #expect(owner(11, nil, helper, among: apps + [second]) == nil)
        #expect(owner(11, nil, helper, among: apps + [second], parents: [11: 13, 13: 12]) == 12)
    }

    @Test func onlyAnAcceptedCallComesBeforeAKnownOne() {
        let endpoint = MeetingEndpoint(app: .other, pid: 10, source: chrome)
        let any = MeetingSignal.confirmed(endpoint)
        let teams = MeetingEndpoint(app: .teams, pid: 42)
        func merged(
            _ answer: MeetingSignal,
            _ ordinary: MeetingSignal,
            accepted: MeetingEndpoint? = nil
        ) -> MeetingSignal {
            AnyCall.merged(answer, accepted: accepted, ordinary: ordinary)
        }
        for known in [MeetingSignal.confirmed(teams), .possible(teams)] {
            #expect(merged(any, known, accepted: endpoint) == any)
            #expect(merged(any, known) == known)
            #expect(merged(any, known, accepted: teams) == known)
            #expect(merged(.none, known) == known)
        }
        #expect(merged(any, .uncertain) == any)
        #expect(merged(any, .none) == any)
        #expect(merged(.none, .uncertain) == .uncertain)
        #expect(merged(.uncertain, .none) == .uncertain)
        #expect(merged(.none, .none) == .none)
    }
}

@MainActor
struct AnyCallQuestionTests {
    @MainActor
    private final class Fixture {
        let origin = ContinuousClock.Instant.now
        let start = Date(timeIntervalSince1970: 10_000)
        var second = 0
        var withoutSound = false
        var microphone = true
        var sounds = [String]()
        var saved = [[String: String]]()
        lazy var controller = MeetingController(
            preferences: [.other: .ask],
            eligible: { true },
            micAvailable: { [unowned self] in microphone },
            micTurnedOff: { [unowned self] in !microphone },
            save: { _, _ in },
            anyCall: { ordinary, _, _, _ in ordinary },
            saveNeverAsk: { [unowned self] in saved.append($0) },
            addsSound: { [unowned self] _ in !withoutSound },
            leavesOutSound: { [unowned self] _ in withoutSound },
            renew: { [unowned self] endpoint, continuing in
                sounds.append("\(continuing ? "keep" : "start") \(endpoint.bundleID ?? "none")")
                return true
            },
            endAudio: {},
            now: { [unowned self] in start.addingTimeInterval(Double(second)) },
            clock: { [unowned self] in origin.advanced(by: .seconds(second)) },
            schedulesChecks: false
        )

        func see(_ signal: MeetingSignal, times: Int = 1) throws {
            for _ in 0..<times {
                second += 1
                let check = try #require(controller.beginCheck())
                controller.complete(check, signal: signal)
            }
        }
    }

    private let call = MeetingSignal.confirmed(
        MeetingEndpoint(app: .other, pid: 10, call: 1, source: chrome)
    )

    @Test func nothingIsRecordedBeforeTheClick() throws {
        let fixture = Fixture()
        try fixture.see(call, times: 20)
        let offer = try #require(fixture.controller.status.offer)
        #expect(offer.question == "Are you on a call?")
        #expect(offer.acceptTitle == "Record It")
        #expect(offer.explanation.contains("Google Chrome"))
        #expect(offer.explanation.contains("other tabs and private windows"))
        #expect(fixture.sounds.isEmpty)
        #expect(!fixture.controller.status.inCall)
    }

    @Test func oneClickRecordsUntilTheCallEnds() throws {
        let fixture = Fixture()
        try fixture.see(call)
        fixture.controller.respond(to: try #require(fixture.controller.status.offer), accept: true)
        try fixture.see(call, times: 30)
        #expect(fixture.sounds.first == "start com.google.Chrome")
        #expect(fixture.sounds.dropFirst().allSatisfy { $0 == "keep com.google.Chrome" })
        #expect(fixture.controller.status.caption?.hasPrefix("Google Chrome") == true)
        let count = fixture.sounds.count
        try fixture.see(.none, times: 3)
        #expect(fixture.sounds.count == count)
        #expect(!fixture.controller.status.inCall)
        #expect(fixture.controller.status.previous?.source == chrome)
    }

    @Test(arguments: [true, false])
    func oneCallIsAskedAboutOnce(skipped: Bool) throws {
        let fixture = Fixture()
        try fixture.see(call)
        let offer = try #require(fixture.controller.status.offer)
        if skipped { fixture.controller.respond(to: offer, accept: false) }
        try fixture.see(call, times: 26)
        #expect(fixture.controller.status.offer == nil)
        try fixture.see(call, times: 600)
        #expect(fixture.controller.status.offer == nil)
        #expect(fixture.sounds.isEmpty)
        let check = try #require(fixture.controller.beginCheck())
        #expect(check.refused.contains(offer.endpoint))
        #expect(check.accepted == nil)
        fixture.controller.complete(check, signal: call)
        try fixture.see(.none)
        try fixture.see(
            .confirmed(MeetingEndpoint(app: .other, pid: 10, call: 2, source: chrome))
        )
        #expect(fixture.controller.status.offer != nil)
    }

    @Test func aStoppedTeamsCallStaysStoppedThroughAGap() throws {
        let teams = MeetingEndpoint(app: .teams, pid: 42)
        var sounds = 0
        let controller = MeetingController(
            preferences: [.other: .ask, .teams: .always],
            eligible: { true },
            save: { _, _ in },
            anyCall: { ordinary, _, _, _ in ordinary },
            renew: { _, _ in
                sounds += 1
                return true
            },
            endAudio: {},
            schedulesChecks: false
        )
        func see(_ ordinary: MeetingSignal) throws {
            let check = try #require(controller.beginCheck())
            controller.complete(
                check,
                signal: AnyCall.merged(.none, accepted: check.accepted, ordinary: ordinary)
            )
        }
        try see(.confirmed(teams))
        #expect(sounds == 1)
        controller.stop(try #require(controller.status.episode))
        try see(.uncertain)
        try see(.confirmed(teams))
        #expect(sounds == 1)
        #expect(!controller.status.inCall)
    }

    @Test func aLockIsPassedOnOnceAndIsNoSkip() throws {
        let fixture = Fixture()
        try fixture.see(call)
        let offer = try #require(fixture.controller.status.offer)
        fixture.controller.respond(to: offer, accept: true)
        try fixture.see(call)
        fixture.controller.suspend()
        fixture.second += 1
        let check = try #require(fixture.controller.beginCheck())
        #expect(check.interrupted == offer.endpoint)
        #expect(check.refused.isEmpty)
        fixture.controller.complete(check, signal: .none)
        fixture.second += 1
        #expect(fixture.controller.beginCheck()?.interrupted == nil)
    }

    @Test func aMicrophoneThatIsOffIsNamedInTheQuestion() throws {
        let fixture = Fixture()
        fixture.microphone = false
        try fixture.see(call)
        let offer = try #require(fixture.controller.status.offer)
        #expect(offer.explanation.contains("Your microphone is off in Recall"))
        #expect(!offer.explanation.contains("both sides"))
        fixture.microphone = true
        try fixture.see(call)
        let next = try #require(fixture.controller.status.offer)
        #expect(next.explanation.contains("both sides"))
        #expect(fixture.sounds.isEmpty)
    }

    @Test func switchedOffNothingIsReadShownOrStarted() async throws {
        let name = "test.example.any-call.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(!AnyCall.isSwitchedOn(nil))
        #expect(!AnyCall.isSwitchedOn(defaults))
        let withoutDefaults = AppDelegate.anyCallCheck(in: nil) == nil
        #expect(withoutDefaults)
        let withoutSwitch = AppDelegate.anyCallCheck(in: defaults) == nil
        #expect(withoutSwitch)
        #expect(AppDelegate.meetingPreferences(in: defaults).isEmpty)
        defaults.set("ask", forKey: AppDelegate.meetingPreferencePrefix + "other")
        #expect(AppDelegate.meetingPreferences(in: defaults).isEmpty)
        for wanted in [[MeetingApp: MeetingPreference](), [.other: .ask]] {
            let controller = MeetingController(
                preferences: wanted,
                eligible: { true },
                save: { _, _ in },
                renew: { _, _ in true },
                endAudio: {}
            )
            controller.refresh()
            #expect(!controller.offersAnyCall)
            #expect(!controller.monitoring)
            #expect(!controller.configured)
            #expect(controller.beginCheck() == nil)
            #expect(controller.preferences[.other] == nil)
            #expect(controller.status == MeetingStatus())
            controller.shutdown()
        }
        #expect(
            defaults.persistentDomain(forName: name)?.keys.sorted() == [
                "meetingNotesPreference.other"
            ]
        )
    }

    @Test func switchedOffTheOldOffersKeepTheirSettings() throws {
        let name = "test.example.any-call.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefix = AppDelegate.meetingPreferencePrefix
        for (app, value) in [("teams", "always"), ("zoom", "off"), ("meet", "ask")] {
            defaults.set(value, forKey: prefix + app)
        }
        let old: [MeetingApp: MeetingPreference] = [.teams: .always, .zoom: .off, .meet: .ask]
        #expect(AppDelegate.meetingPreferences(in: defaults) == old)
        defaults.set(true, forKey: AnyCall.switchKey)
        let withSwitch = AppDelegate.anyCallCheck(in: defaults) != nil
        #expect(withSwitch)
        var on = old
        on[.other] = .ask
        #expect(AppDelegate.meetingPreferences(in: defaults) == on)
        defaults.set("off", forKey: prefix + "other")
        on[.other] = .off
        #expect(AppDelegate.meetingPreferences(in: defaults) == on)
    }

    @Test(arguments: [
        (
            MeetingApp.zoom, "Take notes for Zoom?", "Allow This App’s Audio During Call",
            "Recall will use your microphone notes, unless the microphone is off. If the call is confirmed, it will add Zoom’s sound, including other windows. Get everyone’s consent first."
        ),
        (
            MeetingApp.meet, "Take notes for Google Meet?", "Record All Browser Sound During Call",
            "Recall will record sound from every tab in this browser, not only Meet, until the call ends. Private windows are included. Another call in this browser can keep it going. If Recall sees a blocked site or an unreadable window that your settings leave out, it leaves that sound out and uses only your microphone, unless the microphone is off. Get everyone’s consent first."
        ),
        (
            MeetingApp.teams, "Take notes for Microsoft Teams?",
            "Allow This App’s Audio During Call",
            "If the call is confirmed, Recall will add sound from this app, including other windows. Get everyone’s consent first."
        ),
    ])
    func switchedOffTheOldOffersReadAsBefore(
        _ app: MeetingApp,
        _ question: String,
        _ menuTitle: String,
        _ explanation: String
    ) throws {
        var second = 0
        let origin = ContinuousClock.Instant.now
        let controller = MeetingController(
            preferences: [app: .ask],
            eligible: { true },
            save: { _, _ in },
            renew: { _, _ in true },
            endAudio: {},
            clock: { origin.advanced(by: .seconds(second)) },
            schedulesChecks: false
        )
        second += 1
        controller.complete(
            try #require(controller.beginCheck()),
            signal: .confirmed(MeetingEndpoint(app: app, pid: 42))
        )
        let offer = try #require(controller.status.offer)
        #expect(offer.question == question)
        #expect(offer.acceptTitle == "Take Notes")
        #expect(offer.menuTitle == menuTitle)
        #expect(offer.explanation == explanation)
        #expect(!offer.microphoneIsOff)
    }

    @Test func anAppSetToOffIsNotAskedAboutAfterARestart() {
        let controller = MeetingController(
            preferences: [.other: .ask, .zoom: .off, .teams: .off, .webex: .ask],
            eligible: { true },
            save: { _, _ in },
            anyCall: { ordinary, _, _, _ in ordinary },
            renew: { _, _ in true },
            endAudio: {},
            schedulesChecks: false
        )
        #expect(controller.beginCheck()?.never == ["us.zoom.xos", "com.microsoft.teams2"])
    }

    @Test func notForThisAppIsRememberedAndCanBeTakenBack() throws {
        let fixture = Fixture()
        try fixture.see(call)
        fixture.controller.neverAsk(for: try #require(fixture.controller.status.offer))
        #expect(fixture.controller.status.offer == nil)
        #expect(fixture.saved == [["com.google.Chrome": "Google Chrome"]])
        #expect(fixture.controller.beginCheck()?.never == ["com.google.Chrome"])
        fixture.controller.askAgain(for: "com.google.Chrome")
        #expect(fixture.saved.last == [:])
        #expect(fixture.sounds.isEmpty)
    }

    @Test func aBrowserWithoutItsSoundSaysSo() throws {
        let fixture = Fixture()
        fixture.withoutSound = true
        try fixture.see(call)
        let offer = try #require(fixture.controller.status.offer)
        #expect(!offer.addsSound)
        #expect(offer.explanation.contains("sound stays off"))
        fixture.controller.respond(to: offer, accept: true)
        try fixture.see(call, times: 5)
        #expect(fixture.sounds.isEmpty)
        #expect(fixture.controller.status.microphoneOnly)
    }

    @Test func aBrowserFollowsTheSettingForPrivateWindows() throws {
        let panel = try PanelSearchFixture()
        let browser = MeetingEndpoint(app: .other, pid: 10, source: chrome)
        let app = MeetingEndpoint(app: .other, pid: 20, source: slack)
        for recorded in [true, false] {
            let context = panel.context.recordingPrivateWindows(recorded)
            try Data("{}".utf8).write(
                to: context.dataDirectory.appendingPathComponent("config.json")
            )
            #expect(
                MeetingAccess.soundSource(of: browser, in: context)
                    == (recorded ? chrome.bundleID : nil)
            )
            #expect(MeetingAccess.soundSource(of: app, in: context) == slack.bundleID)
        }
    }

    @Test func anExcludedAppIsNeitherAskedAboutNorHeard() throws {
        let panel = try PanelSearchFixture()
        var config = panel.context.config
        config.exclusions.bundleIDs.insert(slack.bundleID)
        let context = CaptureContext(
            config: config,
            hardware: panel.context.hardware,
            database: panel.context.database,
            mediaFiles: panel.context.mediaFiles
        )
        try Data("{}".utf8).write(to: context.dataDirectory.appendingPathComponent("config.json"))
        let access = try #require(MeetingAccess(context))
        #expect(!access.mayAsk(about: slack.bundleID))
        #expect(access.mayAsk(about: chrome.bundleID))
        let app = MeetingEndpoint(app: .other, pid: 20, source: slack)
        #expect(MeetingAccess.soundSource(of: app, in: context) == nil)
    }
}
