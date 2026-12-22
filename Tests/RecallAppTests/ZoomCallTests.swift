import Foundation
import RecallCore
import RecallStorage
import Testing
import os

@testable import RecallApp

struct ZoomCallTests {
    private let bundle = "/Applications/Stand-in.app"

    private func program(_ path: String, user: uid_t = 501, started: Double = 200)
        -> ZoomCall.Program
    {
        ZoomCall.Program(path: path, user: user, started: started)
    }

    @Test func onlyThisZoomsOwnNewerHelperCounts() {
        let zoom = program(bundle + "/Contents/MacOS/zoom", started: 100)
        let helper = bundle + "/Contents/Frameworks/CptHost.app/Contents/MacOS/CptHost"
        func runs(_ others: [ZoomCall.Program]) -> Bool {
            ZoomCall.isRunning(zoom: zoom, bundle: bundle, others: others)
        }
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
            !ZoomCall.isRunning(
                zoom: zoom,
                bundle: elsewhere,
                others: [program(elsewhere + "/Contents/MacOS/CptHost")]
            )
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
        #expect(!ZoomCall.isRunning(pid: zoom.processIdentifier, bundle: bundle))
        let helper = try launch(
            "Stand-in.app/Contents/Frameworks/CptHost.app/Contents/MacOS/CptHost"
        )
        defer { helper.terminate() }
        #expect(ZoomCall.isRunning(pid: zoom.processIdentifier, bundle: bundle))
        let elsewhere = URL(fileURLWithPath: "/bin")
        #expect(!ZoomCall.isRunning(pid: zoom.processIdentifier, bundle: elsewhere))
        #expect(!ZoomCall.isRunning(pid: getpid(), bundle: bundle))
    }
}

struct ZoomSignalTests {
    private let zoom = MeetingEndpoint(app: .zoom, pid: 42)

    private func read(
        input: Bool = true,
        output: Bool = true,
        calls: [Int32] = [42],
        assertions: [MeetingSignalAssertion] = [],
        extra: [MeetingSignalProcess] = []
    ) -> MeetingSignal {
        let snapshot = MeetingSignalSnapshot(
            processes: [MeetingSignalProcess(endpoint: zoom, input: input, output: output)] + extra,
            assertions: assertions,
            zoomCalls: calls
        )
        return MeetingSignalReader(sample: { snapshot }).read(enabled: [.zoom])
    }

    @Test func aCallNeedsTheMicrophoneAndThisZoomsHelper() {
        #expect(read() == .confirmed(zoom))
        #expect(read(output: false) == .confirmed(zoom))
        #expect(read(calls: []) == .possible(zoom))
        #expect(read(calls: [41]) == .possible(zoom))
        #expect(read(calls: [41, 42]) == .possible(zoom))
        #expect(read(input: false) == .uncertain)
        #expect(read(input: false, output: false) == .none)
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

    @Test func aHelperThatChangesDuringTheCheckLeavesTheCallUnconfirmed() {
        for calls in [[[], [42]], [[42], []]] as [[[Int32]]] {
            let reads = OSAllocatedUnfairLock(initialState: calls)
            let reader = MeetingSignalReader(sample: {
                MeetingSignalSnapshot(
                    processes: [MeetingSignalProcess(endpoint: zoom, input: true, output: true)],
                    assertions: [],
                    zoomCalls: reads.withLock { $0.removeFirst() }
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
        var granted = true
        var events = [String]()
        lazy var controller = MeetingController(
            preferences: [.zoom: .ask],
            eligible: { true },
            micAvailable: { [unowned self] in microphone },
            save: { _, _ in },
            renew: { [unowned self] endpoint, continuing in
                events.append(endpoint.app.rawValue + (continuing ? " keep" : " start"))
                return granted
            },
            endAudio: { [unowned self] in events.append("discard") },
            finishAudio: { [unowned self] _ in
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
        }
        try fixture.see(.none)
        #expect(fixture.events == ["zoom start", "zoom keep", "discard"])
        let review = try #require(controller.status.previous)
        #expect(!review.microphoneOnly)
        #expect(review.soundLost)
        #expect(review.end.timeIntervalSince(review.start) == 4)
        #expect(controller.incompleteReviews == [review.id])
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

    @Test func aMicrophoneReviewLeavesOutSystemSoundAndSaysSo() async throws {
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
            for _ in 0..<500 where model.loading { try await Task.sleep(for: .milliseconds(10)) }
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
