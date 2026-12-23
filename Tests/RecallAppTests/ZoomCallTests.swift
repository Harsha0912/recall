import Foundation
import RecallCore
import RecallStorage
import Testing
import os

@testable import RecallApp

struct ZoomCallTests {
    private let bundle = "/Applications/Stand-in.app"

    private func program(
        _ path: String,
        pid: Int32 = 9,
        user: uid_t = 501,
        started: Double = 200
    )
        -> ZoomCall.Program
    {
        ZoomCall.Program(pid: pid, path: path, user: user, started: started)
    }

    @Test func onlyThisZoomsOwnNewerHelperCounts() {
        let zoom = program(bundle + "/Contents/MacOS/zoom", started: 100)
        let helper = bundle + "/Contents/Frameworks/CptHost.app/Contents/MacOS/CptHost"
        func runs(_ others: [ZoomCall.Program]) -> Bool {
            ZoomCall.helper(of: zoom, bundle: bundle, others: others) != nil
        }
        let newest = ZoomCall.helper(
            of: zoom,
            bundle: bundle,
            others: [program(helper, pid: 7, started: 300), program(helper, pid: 8)]
        )
        #expect(newest?.pid == 7)
        #expect(runs([program(helper)]))
        #expect(runs([program(helper, started: 50), program(helper)]))
        #expect(!runs([]))
        #expect(!runs([program(helper, started: 99)]))
        #expect(!runs([program(helper, user: 502)]))
        #expect(!runs([program("/Applications/Other.app/Contents/MacOS/CptHost")]))
        #expect(!runs([program("/Applications/Stand-in.app.old/Contents/MacOS/CptHost")]))
        #expect(!runs([program(bundle + "/Contents/MacOS/NotCptHost")]))
        let elsewhere = "/Applications/Other.app"
        #expect(
            ZoomCall.helper(
                of: zoom,
                bundle: elsewhere,
                others: [program(elsewhere + "/Contents/MacOS/CptHost")]
            ) == nil
        )
    }

    @Test func aStandInHelperIsFoundWhileItRuns() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-zoom-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func launch(_ path: String) throws -> Process {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try FileManager.default.copyItem(
                at: URL(fileURLWithPath: "/bin/sleep"),
                to: file
            )
            let process = Process()
            process.executableURL = file
            process.arguments = ["600"]
            try process.run()
            return process
        }
        let zoom = try launch("Stand-in.app/Contents/MacOS/zoom")
        defer { zoom.terminate() }
        let bundle = root.appendingPathComponent("Stand-in.app")
        #expect(ZoomCall.helper(of: zoom.processIdentifier, bundle: bundle) == nil)
        let helper = try launch(
            "Stand-in.app/Contents/Frameworks/CptHost.app/Contents/MacOS/CptHost"
        )
        defer { helper.terminate() }
        let found = ZoomCall.helper(of: zoom.processIdentifier, bundle: bundle)
        #expect(found?.pid == helper.processIdentifier)
        let elsewhere = URL(fileURLWithPath: "/bin")
        #expect(ZoomCall.helper(of: zoom.processIdentifier, bundle: elsewhere) == nil)
        #expect(ZoomCall.helper(of: getpid(), bundle: bundle) == nil)
    }
}

struct ZoomSignalTests {
    private let zoom = MeetingEndpoint(app: .zoom, pid: 42)

    private func call(_ pid: Int32) -> MeetingEndpoint {
        MeetingEndpoint(app: .zoom, pid: pid, call: 1)
    }

    private func read(
        input: Bool = true,
        output: Bool = true,
        calls: [Int32] = [42],
        assertions: [MeetingSignalAssertion] = [],
        extra: [MeetingSignalProcess] = [],
        gap: Bool = false
    ) -> MeetingSignal {
        let snapshot = MeetingSignalSnapshot(
            processes: [MeetingSignalProcess(endpoint: zoom, input: input, output: output)] + extra,
            assertions: assertions,
            zoomCalls: calls.map(call),
            zoomGap: gap
        )
        return MeetingSignalReader(sample: { snapshot }).read(enabled: [.zoom])
    }

    @Test func aCallNeedsTheMicrophoneAndThisZoomsHelper() {
        #expect(read() == .confirmed(call(42)))
        #expect(read(output: false) == .confirmed(call(42)))
        #expect(read(calls: []) == .possible(zoom))
        #expect(read(calls: [41]) == .possible(zoom))
        #expect(read(calls: [41, 42]) == .possible(zoom))
        #expect(read(input: false) == .uncertain)
        #expect(read(input: false, output: false) == .none)
        #expect(read(input: false, output: false, gap: true) == .uncertain)
        let teams = MeetingSignalAssertion(
            pid: 7,
            name: "Microsoft Teams Call in progress",
            type: "PreventUserIdleDisplaySleep",
            level: 255
        )
        #expect(read(assertions: [teams]) == .possible(zoom))
        let other = MeetingSignalProcess(
            endpoint: MeetingEndpoint(app: .webex, pid: 9),
            input: false,
            output: true
        )
        #expect(read(extra: [other]) == .uncertain)
    }

    @Test func aQuietMomentIsNotTheEndWhileTheHelperRuns() {
        let runs = OSAllocatedUnfairLock(initialState: true)
        let gap = ZoomGap(isInCall: { pid in runs.withLock { $0 } && pid == 42 })
        #expect(!gap.check([], isQuiet: true))
        #expect(!gap.check([call(42)], isQuiet: false))
        #expect(!gap.check([], isQuiet: false))
        #expect(gap.check([], isQuiet: true))
        #expect(gap.check([], isQuiet: true))
        runs.withLock { $0 = false }
        #expect(!gap.check([], isQuiet: true))
        runs.withLock { $0 = true }
        #expect(!gap.check([], isQuiet: true))
    }

    @Test func aHelperThatChangesDuringTheCheckLeavesTheCallUnconfirmed() {
        for calls in [[[], [42]], [[42], []]] as [[[Int32]]] {
            let reads = OSAllocatedUnfairLock(initialState: calls)
            let reader = MeetingSignalReader(sample: {
                MeetingSignalSnapshot(
                    processes: [MeetingSignalProcess(endpoint: zoom, input: true, output: true)],
                    assertions: [],
                    zoomCalls: reads.withLock { $0.removeFirst() }.map(call)
                )
            })
            #expect(reader.read(enabled: [.zoom]) == .possible(zoom))
        }
    }
}

@MainActor
struct ZoomNotesTests {
    private let zoom = MeetingEndpoint(app: .zoom, pid: 14)

    @MainActor
    private final class Fixture {
        let origin = ContinuousClock.Instant.now
        let start = Date(timeIntervalSince1970: 10_000)
        var second = 0
        var microphone = true
        var turnedOff = false
        var granted = true
        var hears = true
        var events = [String]()
        var reports = [@Sendable (Bool) -> Void]()
        lazy var controller = MeetingController(
            preferences: [.zoom: .ask],
            eligible: { true },
            micAvailable: { [unowned self] in microphone },
            micTurnedOff: { [unowned self] in turnedOff },
            save: { _, _ in },
            addsSound: { [unowned self] _ in hears },
            renew: { [unowned self] endpoint, continuing in
                events.append(endpoint.app.rawValue + (continuing ? " keep" : " start"))
                return granted
            },
            endAudio: { [unowned self] in events.append("discard") },
            finishAudio: { [unowned self] report in
                reports.append(report)
                events.append("finish")
                return { [unowned self] in events.append("withdraw") }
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

        func accept() throws {
            controller.respond(to: try #require(controller.status.offer), accept: true)
        }
    }

    @Test func zoomSoundNeedsBothAcceptanceAndAConfirmedCall() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.possible(zoom))
        try fixture.see(.confirmed(zoom))
        #expect(controller.status.offer != nil)
        #expect(fixture.events.isEmpty)
        try fixture.accept()
        #expect(fixture.events.isEmpty)
        try fixture.see(.confirmed(zoom))
        #expect(fixture.events == ["zoom start"])
        #expect(controller.status.active == zoom)
        #expect(!controller.status.microphoneOnly)
        #expect(controller.status.caption == "Zoom · Meeting notes")
        try fixture.see(.confirmed(zoom))
        #expect(fixture.events == ["zoom start", "zoom keep"])
    }

    @Test func microphoneNotesGainZoomSoundOnceTheCallIsConfirmed() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.possible(zoom))
        try fixture.accept()
        try fixture.see(.possible(zoom))
        #expect(controller.status.caption == "Zoom · Microphone notes")
        let episode = controller.status.episode
        #expect(fixture.events.isEmpty)
        try fixture.see(.confirmed(zoom))
        #expect(controller.status.caption == "Zoom · Meeting notes")
        #expect(controller.status.episode == episode)
        try fixture.see(.confirmed(zoom))
        #expect(fixture.events == ["zoom start", "zoom keep"])
    }

    @Test func aConfirmedCallThatCouldOnlyUseTheMicrophoneIsNotOfferedWhileItIsOff() throws {
        let fixture = Fixture()
        fixture.microphone = false
        fixture.hears = false
        try fixture.see(.confirmed(zoom))
        #expect(fixture.controller.status.offer == nil)
        fixture.microphone = true
        try fixture.see(.confirmed(zoom))
        #expect(fixture.controller.status.offer?.addsSound == false)
        let shown = fixture.controller.status.offer
        fixture.microphone = false
        try fixture.see(.confirmed(zoom))
        #expect(fixture.controller.status.offer == shown)
        fixture.turnedOff = true
        try fixture.see(.confirmed(zoom))
        #expect(fixture.controller.status.offer == nil)
        let heard = Fixture()
        heard.microphone = false
        try heard.see(.confirmed(zoom))
        #expect(heard.controller.status.offer?.addsSound == true)
    }

    @Test func theEndOfAZoomCallSavesItsLastWords() throws {
        for ending in [MeetingSignal.none, .uncertain, .possible(zoom)] {
            let fixture = Fixture()
            let controller = fixture.controller
            try fixture.see(.confirmed(zoom))
            try fixture.accept()
            try fixture.see(.confirmed(zoom))
            try fixture.see(.confirmed(zoom))
            fixture.microphone = false
            try fixture.see(ending)
            #expect(fixture.events == ["zoom start", "zoom keep", "finish"])
            let review = try #require(controller.status.previous)
            #expect(!review.microphoneOnly)
            #expect(!review.soundLost)
            #expect(controller.incompleteReviews == [review.id])
            #expect(controller.status.active == nil)
        }
    }

    @Test func aPrivacyStopDiscardsZoomSound() throws {
        for stop in 0..<3 {
            let fixture = Fixture()
            let controller = fixture.controller
            try fixture.see(.confirmed(zoom))
            try fixture.accept()
            try fixture.see(.confirmed(zoom))
            try fixture.see(.confirmed(zoom))
            fixture.events = []
            switch stop {
            case 0: controller.suspend()
            case 1: controller.stop(try #require(controller.status.episode))
            default: controller.set(.off, for: .zoom)
            }
            #expect(fixture.events == ["discard"])
            #expect(controller.status.active == nil)
            #expect(!controller.incompleteReviews.isEmpty)
        }
    }

    @Test func aDeleteEndsTheZoomNotesAndForgetsTheReview() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.confirmed(zoom))
        try fixture.accept()
        try fixture.see(.confirmed(zoom))
        try fixture.see(.confirmed(zoom))
        fixture.events = []
        controller.suspend(forget: true)
        #expect(fixture.events == ["discard"])
        #expect(controller.status.active == nil)
        #expect(controller.status.previous == nil)
        #expect(controller.incompleteReviews.isEmpty)
        try fixture.see(.confirmed(zoom))
        try fixture.see(.confirmed(zoom))
        #expect(fixture.events == ["discard"])
    }

    @Test func refusedZoomSoundLeavesMicrophoneNotesAndIsNotRetried() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        fixture.granted = false
        try fixture.see(.confirmed(zoom))
        try fixture.accept()
        try fixture.see(.confirmed(zoom))
        #expect(controller.status.active == zoom)
        #expect(controller.status.microphoneOnly)
        fixture.granted = true
        try fixture.see(.confirmed(zoom))
        try fixture.see(.confirmed(zoom))
        #expect(fixture.events == ["zoom start", "discard"])
        try fixture.see(.none)
        #expect(fixture.events == ["zoom start", "discard"])
        let review = try #require(controller.status.previous)
        #expect(review.microphoneOnly)
        #expect(review.noticed != nil)
        #expect(controller.incompleteReviews == [review.id])
        try fixture.see(.confirmed(zoom))
        try fixture.accept()
        try fixture.see(.confirmed(zoom))
        #expect(fixture.events.last == "zoom start")
        #expect(!controller.status.microphoneOnly)
    }

    @Test func losingZoomSoundKeepsTheMicrophoneNotes() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.confirmed(zoom))
        try fixture.accept()
        try fixture.see(.confirmed(zoom))
        let episode = controller.status.episode
        fixture.granted = false
        try fixture.see(.confirmed(zoom))
        #expect(fixture.events == ["zoom start", "zoom keep", "discard"])
        #expect(controller.status.active == zoom)
        #expect(controller.status.microphoneOnly)
        fixture.granted = true
        for signal in [MeetingSignal.confirmed(zoom), .possible(zoom), .confirmed(zoom)] {
            try fixture.see(signal)
            #expect(controller.status.active == zoom)
            #expect(controller.status.episode == episode)
            #expect(
                controller.status.caption
                    == "Zoom · Other people not recorded for the rest of this call"
            )
        }
        try fixture.see(.none)
        #expect(fixture.events == ["zoom start", "zoom keep", "discard"])
        let review = try #require(controller.status.previous)
        #expect(!review.microphoneOnly)
        #expect(review.soundLost)
        #expect(review.end.timeIntervalSince(review.start) == 4)
        #expect(controller.incompleteReviews == [review.id])
    }

    private func missing(_ fixture: Fixture) throws {
        try fixture.see(.confirmed(zoom))
        try fixture.accept()
        for _ in 0..<3 { try fixture.see(.confirmed(zoom)) }
        fixture.events = []
        try fixture.see(.possible(zoom))
    }

    @Test func aMissingHelperBeforeTheAnswerKeepsTheOffer() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.confirmed(zoom))
        let offer = try #require(controller.status.offer)
        try fixture.see(.possible(zoom))
        #expect(controller.status.offer == offer)
        try fixture.accept()
        try fixture.see(.possible(zoom))
        #expect(controller.status.active == zoom)
        #expect(controller.status.microphoneOnly)
        try fixture.see(.confirmed(zoom))
        #expect(fixture.events == ["zoom start"])
        #expect(!controller.status.microphoneOnly)
    }

    @Test(arguments: [false, true])
    func aMissingHelperBeforeTheSoundStartsKeepsTheCall(checkWasRunning: Bool) throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.confirmed(zoom))
        if checkWasRunning {
            let check = try #require(controller.beginCheck())
            try fixture.accept()
            controller.complete(check, signal: .possible(zoom))
        } else {
            try fixture.accept()
            try fixture.see(.possible(zoom))
        }
        #expect(fixture.events.isEmpty)
        #expect(controller.status.inCall)
        try fixture.see(.confirmed(zoom))
        #expect(fixture.events == ["zoom start"])
        #expect(controller.status.active == zoom)
        #expect(!controller.status.microphoneOnly)
    }

    @Test func aMissingHelperWithoutAMicrophoneStillEndsTheCall() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.confirmed(zoom))
        try fixture.accept()
        fixture.microphone = false
        try fixture.see(.possible(zoom))
        #expect(!controller.status.inCall)
        #expect(controller.status.notice == .microphone)
        #expect(fixture.events.isEmpty)
    }

    @Test func anOfferWithoutZoomSoundSaysSoAndKeepsItOff() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        fixture.hears = false
        try fixture.see(.confirmed(zoom))
        let offer = try #require(controller.status.offer)
        #expect(offer.menuTitle == "Use My Microphone Only")
        #expect(offer.explanation.contains("Zoom’s sound stays off"))
        #expect(!offer.explanation.contains("add"))
        fixture.hears = true
        try fixture.accept()
        for _ in 0..<3 { try fixture.see(.confirmed(zoom)) }
        #expect(!fixture.events.contains("zoom start"))
        #expect(controller.status.active == zoom)
        #expect(controller.status.microphoneOnly)
        try fixture.see(.none)
        #expect(try #require(controller.status.previous).microphoneOnly)
        try fixture.see(.confirmed(zoom))
        #expect(try #require(controller.status.offer).explanation.contains("add Zoom’s sound"))
        try fixture.accept()
        try fixture.see(.confirmed(zoom))
        #expect(fixture.events.last == "zoom start")
    }

    @Test func hiddenOrExcludedZoomIsNotHeard() {
        let now = Date(timeIntervalSince1970: 10_000)
        let zoomID = "us.zoom.xos"
        func hears(_ hidden: ShareFilter, _ apps: Set<String> = []) -> Bool {
            var exclusions = ExclusionList.defaults
            exclusions.bundleIDs.formUnion(apps)
            return MeetingAccess(exclusions: exclusions, hidden: hidden).hearsZoom(at: now)
        }
        func hiddenFrom(_ start: Double, to end: Double) -> ShareFilter {
            ShareFilter(
                intervals: [
                    AppHideInterval(
                        bundleID: zoomID,
                        start: now.addingTimeInterval(start),
                        end: now.addingTimeInterval(end)
                    )
                ]
            )
        }
        #expect(hears(ShareFilter()))
        #expect(hears(ShareFilter(bundleIDs: ["com.example.other"])))
        #expect(!hears(ShareFilter(bundleIDs: [zoomID])))
        #expect(!hears(ShareFilter(), [zoomID]))
        #expect(!hears(hiddenFrom(-10, to: 10)))
        #expect(hears(hiddenFrom(-20, to: -10)))
    }

    @Test func theSettingsFileDecidesBeforeEachSound() throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let settings = fixture.context.dataDirectory.appendingPathComponent("config.json")
        func source() -> String? { MeetingAccess.soundSource(of: zoom, in: fixture.context) }
        func write(_ text: String) throws { try Data(text.utf8).write(to: settings) }
        try write(#"{"claudeHiddenBundleIDs":["com.example.other"]}"#)
        #expect(source() == "us.zoom.xos")
        try write(#"{"claudeHiddenBundleIDs":["us.zoom.xos"]}"#)
        #expect(source() == nil)
        try write(#"{"claudeHiddenBundleIDs":[]}"#)
        #expect(source() == "us.zoom.xos")
        try write("{")
        #expect(source() == nil)
        try write("{}")
        for excluded in ["us.zoom", "us.zoom.xos"] {
            fixture.context.exclusions.replace(
                bundleIDs: ExclusionList.defaults.bundleIDs.union([excluded]),
                hosts: ExclusionList.defaults.hosts
            )
            #expect(source() == nil)
        }
    }

    @Test(arguments: [0, 1, 2, 3, 4, 600])
    func soundThatComesLateLeavesTheReviewIncomplete(wait: Int) async throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.possible(zoom))
        try fixture.accept()
        for _ in 0..<wait { try fixture.see(.possible(zoom)) }
        for _ in 0..<3 { try fixture.see(.confirmed(zoom)) }
        try fixture.see(.none)
        #expect(fixture.events == ["zoom start", "zoom keep", "zoom keep", "finish"])
        let review = try #require(controller.status.previous)
        #expect(review.soundCameLate == (wait > 3))
        #expect(!review.microphoneOnly && !review.soundLost)
        #expect(controller.incompleteReviews == [review.id])
        fixture.reports[0](true)
        while controller.savingCallEnd { try await Task.sleep(for: .milliseconds(10)) }
        #expect(controller.incompleteReviews == (wait > 3 ? [review.id] : []))
        for _ in 0..<2 { try fixture.see(.confirmed(zoom)) }
        try fixture.accept()
        for _ in 0..<2 { try fixture.see(.confirmed(zoom)) }
        try fixture.see(.none)
        #expect(try #require(controller.status.previous).soundCameLate == false)
    }

    @Test func lateSoundStillCountsWhenTheHelperQuitsBeforeTheEnd() async throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.possible(zoom))
        try fixture.accept()
        for _ in 0..<10 { try fixture.see(.possible(zoom)) }
        for _ in 0..<3 { try fixture.see(.confirmed(zoom)) }
        try fixture.see(.possible(zoom))
        fixture.reports[0](true)
        while controller.savingCallEnd { try await Task.sleep(for: .milliseconds(10)) }
        try fixture.see(.none)
        let review = try #require(controller.status.previous)
        #expect(review.soundCameLate)
        #expect(controller.incompleteReviews == [review.id])
    }

    @Test func aSlowCheckDoesNotUseUpTheNextCall() throws {
        func call(_ id: Int) -> MeetingSignal {
            .confirmed(MeetingEndpoint(app: .zoom, pid: 14, call: id))
        }
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(call(1))
        try fixture.accept()
        for _ in 0..<2 { try fixture.see(call(1)) }
        let check = try #require(controller.beginCheck())
        fixture.second += 1
        controller.complete(check, signal: call(2))
        #expect(controller.status.active == nil)
        for _ in 0..<2 { try fixture.see(call(2)) }
        #expect(controller.status.offer != nil)
    }

    @Test func aMissingHelperStopsOnlyZoomSound() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try missing(fixture)
        let episode = controller.status.episode
        #expect(fixture.events == ["finish"])
        #expect(controller.status.active == zoom)
        #expect(controller.status.microphoneOnly)
        for signal in [MeetingSignal.confirmed(zoom), .possible(zoom), .confirmed(zoom)] {
            for _ in 0..<2 { try fixture.see(signal) }
            #expect(controller.status.active == zoom)
            #expect(controller.status.episode == episode)
        }
        #expect(fixture.events == ["finish"])
        fixture.reports[0](true)
        try fixture.see(.none)
        #expect(fixture.events == ["finish"])
        let review = try #require(controller.status.previous)
        #expect(review.soundLost)
        #expect(!review.microphoneOnly)
        #expect(review.end.timeIntervalSince(review.start) == 9)
        #expect(controller.incompleteReviews == [review.id])
    }

    @Test(.timeLimit(.minutes(5)), arguments: [false, true])
    func aHelperThatQuitsJustBeforeTheEndIsANormalEnd(savedFirst: Bool) async throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try missing(fixture)
        try fixture.see(.possible(zoom))
        #expect(controller.savingCallEnd)
        if savedFirst {
            fixture.reports[0](true)
            while controller.savingCallEnd { try await Task.sleep(for: .milliseconds(10)) }
        }
        try fixture.see(.none)
        #expect(fixture.events == ["finish"])
        let review = try #require(controller.status.previous)
        #expect(!review.soundLost)
        #expect(!review.microphoneOnly)
        #expect(review.end.timeIntervalSince(review.start) == 2)
        #expect(controller.incompleteReviews == (savedFirst ? [] : [review.id]))
        if !savedFirst { fixture.reports[0](true) }
        while !controller.incompleteReviews.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.incompleteReviews.isEmpty)
    }

    @Test(.timeLimit(.minutes(5)), arguments: [false, true])
    func aNormalEndDoesNotHideSoundLostEarlier(savedFirst: Bool) async throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try missing(fixture)
        try fixture.see(.possible(zoom))
        controller.audioLost(
            fixture.start.addingTimeInterval(1)...fixture.start.addingTimeInterval(2)
        )
        if !savedFirst { try fixture.see(.none) }
        fixture.reports[0](true)
        while controller.savingCallEnd { try await Task.sleep(for: .milliseconds(10)) }
        if savedFirst { try fixture.see(.none) }
        let review = try #require(controller.status.previous)
        #expect(!review.soundLost)
        #expect(controller.incompleteReviews == [review.id])
    }

    @Test func aPauseAfterTheHelperIsGoneDropsTheUnsavedSound() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try missing(fixture)
        controller.suspend()
        #expect(fixture.events == ["finish", "withdraw"])
        let review = try #require(controller.status.previous)
        #expect(review.soundLost)
        #expect(controller.incompleteReviews == [review.id])
    }

    @Test func anotherHelperIsAnotherCall() throws {
        func call(_ id: Int) -> MeetingSignal {
            .confirmed(MeetingEndpoint(app: .zoom, pid: 14, call: id))
        }
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(call(1))
        try fixture.accept()
        for _ in 0..<3 { try fixture.see(call(1)) }
        #expect(fixture.events == ["zoom start", "zoom keep", "zoom keep"])
        fixture.events = []
        try fixture.see(call(2))
        #expect(fixture.events == ["finish"])
        #expect(controller.status.active == nil)
        #expect(controller.status.previous != nil)
        try fixture.see(call(2))
        #expect(fixture.events == ["finish"])
        controller.respond(to: try #require(controller.status.offer), accept: false)
        for _ in 0..<2 { try fixture.see(call(2)) }
        #expect(controller.status.offer == nil)
        try fixture.see(call(3))
        try fixture.see(call(3))
        #expect(controller.status.offer != nil)
        #expect(fixture.events == ["finish"])
    }

    @Test func aNewHelperBeforeTheAnswerNeedsANewOffer() throws {
        func call(_ id: Int) -> MeetingSignal {
            .confirmed(MeetingEndpoint(app: .zoom, pid: 14, call: id))
        }
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(call(1))
        try fixture.accept()
        try fixture.see(call(2))
        #expect(fixture.events.isEmpty)
        #expect(controller.status.active == nil)
        try fixture.see(call(2))
        #expect(controller.status.offer != nil)
        #expect(fixture.events.isEmpty)
    }

    @Test func losingZoomSoundWithoutAMicrophoneEndsTheNotes() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.confirmed(zoom))
        try fixture.accept()
        try fixture.see(.confirmed(zoom))
        try fixture.see(.confirmed(zoom))
        fixture.granted = false
        fixture.microphone = false
        try fixture.see(.confirmed(zoom))
        #expect(fixture.events == ["zoom start", "zoom keep", "zoom keep", "discard"])
        #expect(controller.status.active == nil)
        #expect(controller.status.notice == .audioStopped)
        #expect(controller.incompleteReviews.count == 1)
    }

    @Test func aMissingMicrophoneAfterTheCallKeepsItsLastWords() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.confirmed(zoom))
        try fixture.accept()
        try fixture.see(.confirmed(zoom))
        fixture.microphone = false
        try fixture.see(.possible(zoom))
        try fixture.see(.possible(zoom))
        #expect(fixture.events == ["zoom start", "finish"])
        #expect(controller.status.notice == nil)
        #expect(controller.status.offer == nil)
        controller.suspend()
        #expect(fixture.events == ["zoom start", "finish", "withdraw"])
    }

    @Test(.timeLimit(.minutes(5)))
    func aMicrophoneReviewLeavesOutSystemSoundAndSaysSo() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let range = try #require(
            MeetingNotesRange(start: fixture.start, end: fixture.start.addingTimeInterval(20))
        )
        for (stream, text) in [(AudioStream.mic, "My own words"), (.system, "Another tab")] {
            try fixture.context.database.transcripts.insert(
                TranscriptRecord(
                    stream: stream,
                    startedAt: fixture.start.addingTimeInterval(4),
                    endedAt: fixture.start.addingTimeInterval(6),
                    text: text
                )
            )
        }
        for microphoneOnly in [true, false] {
            let model = MeetingNotesModel(
                context: fixture.context,
                range: range,
                app: .zoom,
                microphoneOnly: microphoneOnly,
                canAccess: { true }
            )
            model.refresh()
            while model.loading { try await Task.sleep(for: .milliseconds(10)) }
            #expect(model.lines.count == (microphoneOnly ? 1 : 2))
            #expect(model.source.contains("Zoom’s sound wasn’t added") == microphoneOnly)
            #expect(model.contextText.contains("Use only microphone transcript") == microphoneOnly)
            model.clear()
        }
    }

    @Test func aReviewNamesTheRightGap() throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let range = try #require(
            MeetingNotesRange(start: fixture.start, end: fixture.start.addingTimeInterval(20))
        )
        let late = MeetingNotesModel(
            context: fixture.context,
            range: range,
            app: .zoom,
            soundCameLate: true,
            isIncomplete: { true },
            canAccess: { true }
        )
        #expect(late.gap.contains("Zoom’s sound was on for only part of this call"))
        #expect(late.contextText.hasSuffix(late.gap))
        for soundLost in [true, false] {
            let model = MeetingNotesModel(
                context: fixture.context,
                range: range,
                app: .zoom,
                soundLost: soundLost,
                isIncomplete: { true },
                canAccess: { true }
            )
            #expect(model.gap.contains("Zoom’s sound stopped during this call") == soundLost)
            #expect((model.gap == MeetingNotesModel.incompleteNote) != soundLost)
            #expect(model.contextText.hasSuffix(model.gap))
        }
    }

    @Test(.timeLimit(.minutes(5)), arguments: [false, true])
    func lateSoundGetsOneWarningEvenIfItAlsoStartedSlowly(startedSlowly: Bool) async throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.possible(zoom))
        try fixture.accept()
        for _ in 0..<5 { try fixture.see(.possible(zoom)) }
        for _ in 0..<3 { try fixture.see(.confirmed(zoom)) }
        try fixture.see(.none)
        fixture.reports[0](!startedSlowly)
        while controller.savingCallEnd { try await Task.sleep(for: .milliseconds(10)) }
        let review = try #require(controller.status.previous)
        #expect(controller.incompleteReviews == [review.id])
        let history = try PanelSearchFixture()
        defer { history.clean() }
        let model = MeetingNotesModel(
            context: history.context,
            range: try #require(MeetingNotesRange(start: review.start, end: review.end)),
            app: review.app,
            microphoneOnly: review.microphoneOnly,
            soundLost: review.soundLost,
            soundCameLate: review.soundCameLate,
            isIncomplete: { controller.incompleteReviews.contains(review.id) },
            canAccess: { true }
        )
        model.refresh()
        while model.loading { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.warnings == [model.gap])
        #expect(model.gap.contains("Zoom’s sound was on for only part of this call"))
        #expect(!model.contextText.contains(MeetingNotesModel.incompleteNote))
    }

    @Test func refusedSoundWithoutAMicrophoneEndsTheNotes() throws {
        for losesMicrophoneLater in [false, true] {
            let fixture = Fixture()
            let controller = fixture.controller
            fixture.granted = false
            fixture.microphone = losesMicrophoneLater
            try fixture.see(.confirmed(zoom))
            try fixture.accept()
            try fixture.see(.confirmed(zoom))
            #expect((controller.status.active == zoom) == losesMicrophoneLater)
            fixture.microphone = false
            try fixture.see(.confirmed(zoom))
            #expect(controller.status.active == nil)
            #expect(
                controller.status.notice == (losesMicrophoneLater ? .microphone : .audioStopped)
            )
        }
    }

    @Test func skippingOrIgnoringTheOfferNeverStartsZoomSound() throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try fixture.see(.confirmed(zoom))
        controller.respond(to: try #require(controller.status.offer), accept: false)
        for _ in 0..<5 { try fixture.see(.confirmed(zoom)) }
        try fixture.see(.none)
        try fixture.see(.confirmed(zoom))
        for _ in 0..<30 { try fixture.see(.confirmed(zoom)) }
        #expect(controller.status.active == nil)
        #expect(fixture.events.isEmpty)
        controller.set(.always, for: .zoom)
        #expect(controller.preferences[.zoom] == .ask)
    }

    @Test func theMenuWarnsAboutZoomSoundOnlyWhenItIsUsed() {
        var state = MenuState()
        state.lastTick = .recording
        state.sourceLines = ["Audio: mic recording, system off, 0 clips saved"]
        state.meeting = MeetingStatus(active: zoom, microphoneOnly: true)
        #expect(state.audioIssue == nil)
        state.meeting.microphoneOnly = false
        #expect(state.audioIssue == .unavailable)
    }

    @Test(arguments: [MeetingApp.zoom, .teams, .meet])
    func theMenuNeverSaysItRecordsACallWhileItsSoundWaits(_ app: MeetingApp) {
        var state = MenuState()
        state.isDatabaseOpen = true
        state.lastTick = .recording
        let call = MeetingEndpoint(app: app, pid: 14)
        state.meeting = MeetingStatus(active: call, episode: UUID())
        let waiting = MenuEntry.info(app.displayName + " · Waiting to record its sound")
        state.sourceLines = ["Audio: mic recording, system recording, 0 clips saved"]
        #expect(!MenuModel.entries(for: state).contains(waiting))
        state.sourceLines = ["Audio: mic recording, system waiting to retry (synthetic)"]
        #expect(MenuModel.entries(for: state).contains(waiting))
        #expect(state.audioIssue == .unavailable)
        state.meeting.microphoneOnly = true
        #expect(state.meetingCaption == app.displayName + " · Microphone notes")
    }
}
