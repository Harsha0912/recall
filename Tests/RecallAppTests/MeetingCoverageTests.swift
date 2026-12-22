import Foundation
import RecallKit
import RecallStorage
import Testing
import os

@testable import RecallApp

@MainActor
struct MeetingCoverageTests {
    private let teams = MeetingEndpoint(app: .teams, pid: 12)
    private let zoom = MeetingEndpoint(app: .zoom, pid: 14)
    private let webex = MeetingEndpoint(app: .webex, pid: 16)

    @MainActor
    private final class Fixture {
        let origin = ContinuousClock.Instant.now
        let start = Date(timeIntervalSince1970: 10_000)
        var second = 0
        var available = true
        var missing: ClosedRange<Date>?
        var granted = true
        var events = [String]()
        var reports = [@Sendable (Bool) -> Void]()
        let initial: [MeetingApp: MeetingPreference]
        lazy var controller = MeetingController(
            preferences: initial,
            eligible: { [unowned self] in available },
            save: { _, _ in },
            renew: { [unowned self] _, _ in granted },
            endAudio: { [unowned self] in events.append("discard") },
            finishAudio: { [unowned self] report in
                events.append("finish")
                reports.append(report)
                return { [unowned self] in events.append("withdraw") }
            },
            finishMicrophone: { [unowned self] _, _, report in
                events.append("wait")
                reports.append(report)
                return {}
            },
            microphoneGap: { [unowned self] in missing },
            now: { [unowned self] in start.addingTimeInterval(Double(second)) },
            clock: { [unowned self] in origin.advanced(by: .seconds(second)) },
            schedulesChecks: false
        )

        init(_ initial: [MeetingApp: MeetingPreference] = [.teams: .always, .webex: .always]) {
            self.initial = initial
        }

        func see(_ signal: MeetingSignal) throws {
            second += 1
            let check = try #require(controller.beginCheck())
            controller.complete(check, signal: signal)
        }

        func incomplete() throws -> Bool {
            controller.incompleteReviews.contains(try #require(controller.status.previous).id)
        }

        func settles(_ expected: Bool) async throws -> Bool {
            for _ in 0..<6000 where try incomplete() != expected {
                try await Task.sleep(for: .milliseconds(10))
            }
            return try incomplete() == expected
        }
    }

    private func inCall(_ fixture: Fixture) throws {
        try fixture.see(.confirmed(teams))
        try fixture.see(.confirmed(teams))
        #expect(fixture.events.isEmpty)
    }

    @Test func aCallThatEndsKeepsItsLastWordsAndClearsTheWarningOnceSaved() async throws {
        for signal in [MeetingSignal.none, .uncertain, .possible(teams), .confirmed(webex)] {
            let fixture = Fixture()
            try inCall(fixture)
            try fixture.see(signal)
            #expect(fixture.events == ["finish"])
            #expect(try fixture.incomplete())
            fixture.reports[0](true)
            #expect(try await fixture.settles(false))
            fixture.reports[0](false)
            #expect(try await fixture.settles(true))
        }
    }

    enum Stop: CaseIterable {
        case lockOrPause, unavailableAtTheEnd, stopNotes, turnedOff, denied, stalled
    }

    @Test(arguments: Stop.allCases)
    func aPrivacyStopDiscardsAndLeavesTheReviewIncomplete(_ stop: Stop) throws {
        let fixture = Fixture()
        let controller = fixture.controller
        try inCall(fixture)
        switch stop {
        case .lockOrPause: controller.suspend()
        case .unavailableAtTheEnd:
            let check = try #require(controller.beginCheck())
            fixture.available = false
            controller.complete(check, signal: .none)
        case .stopNotes: controller.stop(try #require(controller.status.episode))
        case .turnedOff: controller.set(.off, for: .teams)
        case .denied:
            fixture.granted = false
            try fixture.see(.confirmed(teams))
        case .stalled:
            fixture.second += 3
            _ = controller.beginCheck()
        }
        #expect(fixture.events == ["discard"])
        #expect(try fixture.incomplete())
        controller.suspend(forget: true)
        #expect(controller.incompleteReviews.isEmpty)
    }

    @Test(arguments: [true, false])
    func withdrawingConsentWhileTheEndIsSavingDiscardsIt(turnedOff: Bool) async throws {
        let fixture = Fixture()
        try inCall(fixture)
        try fixture.see(.none)
        fixture.controller.set(.off, for: .webex)
        #expect(fixture.events == ["finish"])
        #expect(fixture.controller.savingCallEnd)
        if turnedOff {
            fixture.controller.set(.off, for: .teams)
        } else {
            fixture.controller.suspend()
        }
        #expect(fixture.events == ["finish", "withdraw"])
        #expect(!fixture.controller.savingCallEnd)
        #expect(try fixture.incomplete())
    }

    @Test func turningOffTheEndedAppLeavesTheNextCallRecording() throws {
        let fixture = Fixture()
        try inCall(fixture)
        try fixture.see(.confirmed(webex))
        try fixture.see(.confirmed(webex))
        #expect(fixture.controller.status.active == webex)
        fixture.controller.set(.off, for: .teams)
        #expect(fixture.events == ["finish", "withdraw"])
        try fixture.see(.confirmed(webex))
        #expect(fixture.controller.status.active == webex)
    }

    @Test func anInterruptionAfterTheEndIsSavedLeavesItAlone() async throws {
        let fixture = Fixture()
        try inCall(fixture)
        try fixture.see(.none)
        fixture.reports[0](true)
        #expect(try await fixture.settles(false))
        fixture.controller.suspend()
        #expect(fixture.events == ["finish"])
        #expect(try !fixture.incomplete())
    }

    @Test func aMicrophoneOnlyReviewWaitsForItsLastWords() async throws {
        let fixture = Fixture([.zoom: .ask])
        try fixture.see(.possible(zoom))
        let offer = try #require(fixture.controller.status.offer)
        fixture.controller.respond(to: offer, accept: true)
        try fixture.see(.possible(zoom))
        try fixture.see(.possible(zoom))
        try fixture.see(.none)
        #expect(fixture.events == ["wait"])
        #expect(try fixture.incomplete())
        fixture.reports[0](true)
        #expect(try await fixture.settles(false))
    }

    enum MicrophoneLoss: CaseIterable, Sendable {
        case before, during, afterTheEnd, afterTheReport
    }

    @Test(.timeLimit(.minutes(5)), arguments: MicrophoneLoss.allCases)
    func aLostMicrophoneClipMakesOnlyItsOwnCallIncomplete(_ loss: MicrophoneLoss) async throws {
        let fixture = Fixture()
        let controller = fixture.controller
        func lose(_ from: Double, _ to: Double) {
            controller.audioLost(
                fixture.start.addingTimeInterval(from)...fixture.start.addingTimeInterval(to)
            )
        }
        if loss == .before { lose(-30, 0) }
        try inCall(fixture)
        try fixture.see(.confirmed(teams))
        if loss == .during { lose(0, 2) }
        try fixture.see(.none)
        if loss == .afterTheEnd { lose(2, 4) }
        fixture.reports[0](true)
        while fixture.controller.savingCallEnd { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try fixture.incomplete() == (loss == .during || loss == .afterTheEnd))
        if loss == .afterTheReport { lose(2, 4) }
        #expect(try fixture.incomplete() == (loss != .before))
        controller.suspend(forget: true)
        #expect(controller.incompleteReviews.isEmpty)
    }

    enum ZoomLoss: CaseIterable, Sendable {
        case none, during, afterTheEnd
    }

    @Test(.timeLimit(.minutes(5)), arguments: ZoomLoss.allCases)
    func aLateCompleteNeverClearsALossFromMicrophoneNotes(_ loss: ZoomLoss) async throws {
        let fixture = Fixture([.zoom: .ask])
        try fixture.see(.possible(zoom))
        let offer = try #require(fixture.controller.status.offer)
        fixture.controller.respond(to: offer, accept: true)
        try fixture.see(.possible(zoom))
        try fixture.see(.possible(zoom))
        try fixture.see(.possible(zoom))
        let lost = fixture.start...fixture.start.addingTimeInterval(3)
        if loss == .during { fixture.controller.audioLost(lost) }
        try fixture.see(.none)
        #expect(fixture.events == ["wait"])
        #expect(try fixture.incomplete())
        if loss == .afterTheEnd { fixture.controller.audioLost(lost) }
        fixture.reports[0](true)
        while fixture.controller.savingCallEnd { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try fixture.incomplete() == (loss != .none))
    }

    enum MicrophoneGap: CaseIterable, Sendable {
        case none, before, edges, during, openAtTheEnd, openAfterTheEnd, reportedLate
    }

    @Test(.timeLimit(.minutes(5)), arguments: MicrophoneGap.allCases, [true, false])
    func aMicrophoneGapInsideTheCallMakesItsReviewIncomplete(
        _ gap: MicrophoneGap,
        microphoneOnly: Bool
    ) async throws {
        let fixture = Fixture(microphoneOnly ? [.zoom: .ask] : [.teams: .always])
        let controller = fixture.controller
        let signal = microphoneOnly ? MeetingSignal.possible(zoom) : .confirmed(teams)
        func range(_ from: Double, _ to: Double) -> ClosedRange<Date> {
            fixture.start.addingTimeInterval(from)...fixture.start.addingTimeInterval(to)
        }
        try fixture.see(signal)
        if microphoneOnly {
            controller.respond(to: try #require(controller.status.offer), accept: true)
        }
        if gap == .before { controller.microphoneMissed(range(-30, 0.5)) }
        for _ in 0..<5 { try fixture.see(signal) }
        if gap == .edges { controller.microphoneMissed(range(-1, microphoneOnly ? 2.6 : 1.6)) }
        if gap == .during { controller.microphoneMissed(range(3, 4.5)) }
        if gap == .openAtTheEnd { fixture.missing = range(4, 7) }
        if gap == .openAfterTheEnd { fixture.missing = range(5.8, 7) }
        try fixture.see(.none)
        #expect(try fixture.incomplete())
        if gap == .reportedLate { controller.microphoneMissed(range(4, 9)) }
        fixture.reports[0](true)
        while controller.savingCallEnd { try await Task.sleep(for: .milliseconds(10)) }
        let lost = [.during, .openAtTheEnd, .reportedLate].contains(gap)
        #expect(try fixture.incomplete() == lost)
    }

    @Test(arguments: [true, false], [true, false])
    func theBrowserAndCoverageWarningsShowTogetherOrAlone(
        silent: Bool,
        incomplete: Bool
    ) async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let start = fixture.start
        let range = try #require(
            MeetingNotesRange(start: start, end: start.addingTimeInterval(20))
        )
        try fixture.context.database.transcripts.insert(
            TranscriptRecord(
                stream: silent ? .mic : .system,
                startedAt: start.addingTimeInterval(4),
                endedAt: start.addingTimeInterval(6),
                text: "The samples arrive on Friday."
            )
        )
        let model = MeetingNotesModel(
            context: fixture.context,
            range: range,
            app: .meet,
            isIncomplete: { incomplete },
            canAccess: { true }
        )
        model.refresh()
        for _ in 0..<500 where model.loading { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.loading)
        let expected =
            (silent ? [MeetingNotesModel.silentNote] : [])
            + (incomplete ? [MeetingNotesModel.incompleteNote] : [])
        #expect(model.warnings == expected)
        for note in [MeetingNotesModel.silentNote, MeetingNotesModel.incompleteNote] {
            #expect(model.contextText.contains(note) == expected.contains(note))
        }
        model.clear()
    }

    @Test func theReviewSaysItsCoverageIsIncompleteUntilTheEndIsSaved() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let start = fixture.start
        let range = try #require(
            MeetingNotesRange(start: start, end: start.addingTimeInterval(20))
        )
        var missing = true
        let model = MeetingNotesModel(
            context: fixture.context,
            range: range,
            app: .teams,
            isIncomplete: { missing },
            canAccess: { true }
        )
        func settled() async throws {
            for _ in 0..<200 where model.loading { try await Task.sleep(for: .milliseconds(10)) }
            #expect(!model.loading)
        }
        try fixture.context.database.transcripts.insert(
            TranscriptRecord(
                stream: .system,
                startedAt: start.addingTimeInterval(4),
                endedAt: start.addingTimeInterval(6),
                text: "I will check the press proof."
            )
        )
        model.refresh()
        try await settled()
        #expect(model.incomplete)
        #expect(model.draft.notes.contains("Only part of the transcript was available."))
        #expect(model.contextText.hasSuffix(MeetingNotesModel.incompleteNote))
        missing = false
        model.checkCoverage()
        try await settled()
        #expect(!model.incomplete)
        #expect(!model.draft.notes.contains("Only part of the transcript was available."))
        #expect(!model.contextText.contains(MeetingNotesModel.incompleteNote))
        model.clear()
    }
}
