import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallApp

@MainActor
struct TimelineFlowTests {
    @Test(.timeLimit(.minutes(1)))
    func scrubbingKeepsTheLastPictureWithItsOwnTimeUntilTheNextIsReady() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let shot = try fixture.moment(20, updated: 23)
        try await fixture.movie(20.5, first: 0xFFFF_0000, second: 0xFF00_00FF)
        var allowed = true
        let model = TickScript().player(SilentSounds())
        defer { model.stop() }

        let panel = SearchPanelModel()
        panel.showTimeline([shot], player: model)
        await model.load(items: [shot], context: fixture.context, canAccess: { allowed })
        #expect(model.held == nil)
        await model.settled()
        #expect(OwnWindowScene.view(of: panel, windowID: 9)?.frames.count == 1)
        let first = try #require(model.image)
        model.seek(to: 2)
        #expect(model.image == nil && model.frameStage == .loading)
        #expect(model.held?.image === first)
        #expect(model.held?.time == fixture.start.addingTimeInterval(20.5))
        #expect(OwnWindowScene.view(of: panel, windowID: 9) == nil)
        #expect(OwnWindowScene.waits(for: panel))
        #expect(model.frameAccessibilityLabel == nil)
        model.seek(to: 0.25)
        model.seek(to: 2)
        #expect(model.held?.image === first)
        await model.settled()
        #expect(model.image != nil && model.held == nil)

        model.seek(to: 0.25)
        #expect(model.held != nil)
        allowed = false
        model.seek(to: 2)
        #expect(model.held == nil && model.image == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aPictureIsNotHeldOverAPlaceThatHasNone() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let shot = try fixture.moment(20, updated: 23)
        try await fixture.movie(20.5, first: 0xFFFF_0000, second: 0xFF00_00FF)
        let bare = try fixture.speech(40, text: "Words without sound")
        let model = TickScript().player(SilentSounds())
        defer { model.stop() }
        await model.load(items: [shot, bare], context: fixture.context)
        await model.settled()
        #expect(model.image != nil)
        model.seek(toLine: try timelineSource(bare))
        #expect(model.image == nil && model.held == nil && !model.frameLoading)

        model.seek(to: 0)
        await model.settled()
        model.seek(to: 2)
        #expect(model.held != nil)
        try fixture.context.database.moments.delete(
            from: fixture.start.addingTimeInterval(20),
            to: fixture.start.addingTimeInterval(24)
        )
        model.seek(to: 2)
        #expect(model.held == nil)
        await model.settled()
        #expect(model.held == nil && model.image == nil)
        #expect(model.frameMessage == "This frame is no longer available.")
    }

    @Test(.timeLimit(.minutes(1)))
    func aDeletedPictureIsNotHeldWhenYouMoveOn() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let shot = try fixture.moment(20, updated: 23)
        try await fixture.movie(20.5, first: 0xFFFF_0000, second: 0xFF00_00FF)
        let model = TickScript().player(SilentSounds())
        defer { model.stop() }
        await model.load(items: [shot], context: fixture.context)
        await model.settled()
        try #require(model.image != nil)
        try fixture.context.database.moments.delete(
            from: fixture.start.addingTimeInterval(20),
            to: fixture.start.addingTimeInterval(24)
        )
        model.seek(to: 2)
        #expect(model.image == nil && model.held == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aPictureWhoseRecordingIsDeletedIsNotHeldEvenIfItsTextStays() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let shot = try fixture.moment(20, updated: 23)
        try await fixture.movie(20.5, first: 0xFFFF_0000, second: 0xFF00_00FF)
        let model = TickScript().player(SilentSounds())
        defer { model.stop() }
        await model.load(items: [shot], context: fixture.context)
        await model.settled()
        try #require(model.image != nil)
        _ = try fixture.context.database.video.deleteSegments(
            from: fixture.start.addingTimeInterval(20),
            to: fixture.start.addingTimeInterval(24)
        )
        model.seek(to: 2)
        #expect(model.image == nil && model.held == nil)
    }

    @Test(.timeLimit(.minutes(10)), arguments: ["recording", "moment", "access"])
    func aHeldPictureGoesWhileTheNextOneIsStillLoading(_ lost: String) async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let shot = try fixture.moment(20, updated: 23)
        try await fixture.movie(20.5, first: 0xFFFF_0000, second: 0xFF00_00FF)
        var allowed = true
        var waiting = false
        let model = TickScript().player(SilentSounds())
        defer { model.stop() }
        await model.load(items: [shot], context: fixture.context, canAccess: { allowed })
        await model.settled()
        try #require(model.image != nil)
        model.beforeDecode = {
            waiting = true
            while waiting { try? await Task.sleep(for: .milliseconds(5)) }
        }
        defer { waiting = false }
        model.seek(to: 2)
        try #require(model.held != nil)
        try await waitUntil("the next picture to load") { waiting }
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.held != nil && model.frameLoading)
        let from = fixture.start.addingTimeInterval(20)
        let to = fixture.start.addingTimeInterval(24)
        switch lost {
        case "recording":
            _ = try fixture.context.database.video.deleteSegments(from: from, to: to)
        case "moment": try fixture.context.database.moments.delete(from: from, to: to)
        default: allowed = false
        }
        try await waitUntil("the held picture to go") { model.held == nil }
        #expect(waiting && model.image == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func pointingAtTheTimelineNamesTheTimeAndApp() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let mail = try fixture.moment(0, updated: 10, app: "Mail")
        let notes = try fixture.moment(60, updated: 70, app: "Notes")
        let evidence = try await TimelineEvidence.load(
            items: [mail, notes],
            context: fixture.context
        )
        let view = TimelineViewport(selection: evidence.selection, width: 400)
        let left = try #require(MomentTimelineTracks.pointed(in: evidence, view, at: 1))
        let right = try #require(MomentTimelineTracks.pointed(in: evidence, view, at: 399))
        #expect(left.hasSuffix(" · Mail") && right.hasSuffix(" · Notes"))
        #expect(!view.ticks(fitted: true).isEmpty)
    }

    @Test func aRowShowsWhatWasReadInsteadOfTheMenus() {
        let text = """
            Inbox
            Drafts
            Sent
            Archive
            Spring schedule
            We moved the opening to Friday so the signs can dry first.
            """
        #expect(
            CapturedText.gist(of: text)
                == "Spring schedule\nWe moved the opening to Friday so the signs can dry first."
        )
        #expect(CapturedText.gist(of: "Done") == "Done" && CapturedText.gist(of: "").isEmpty)
        #expect(CapturedText.gist(of: String(repeating: "word ", count: 5_000)).count <= 280)
        let long = String(repeating: "word ", count: 50) + "\n"
        #expect(CapturedText.gist(of: String(repeating: long, count: 9)).count <= 280)
    }
}

@Test func theTimelineMarksOnlyTheScreensWithNoSavedPicture() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let shot = try fixture.moment(0, updated: 10, app: "Mail")
    let bare = try fixture.moment(12, updated: 20, app: "Notes")
    let spoken = try fixture.speech(14, length: 4)
    try fixture.frameRows([2, 6])
    func missing(_ evidence: TimelineEvidence) -> Set<TimelineSource> {
        evidence.selection.stretches.indices.reduce(into: []) {
            $0.formUnion(MomentTimelineTracks.unpictured(in: evidence, $1))
        }
    }
    let chosen = try await TimelineEvidence.load(
        items: [shot, bare, spoken],
        context: fixture.context
    )
    #expect(missing(chosen) == [try timelineSource(bare)])
    let window = RecentReplayWindow(
        start: fixture.start,
        end: fixture.start.addingTimeInterval(20)
    )
    let replay = try await TimelineEvidence.load(
        items: [shot, bare],
        context: fixture.context,
        window: window
    )
    #expect(missing(replay) == [try timelineSource(bare)])
    for evidence in [chosen, replay] {
        let blank = try #require(evidence.selection.offset(of: try timelineSource(bare)))
        let place = try #require(evidence.selection.place(at: blank + 4))
        #expect(evidence.frame(at: place) == nil)
    }
}
