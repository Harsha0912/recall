import AppKit
import Foundation
import RecallCore
import RecallKit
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

        await model.load(items: [shot], context: fixture.context, canAccess: { allowed })
        #expect(model.held == nil)
        await model.settled()
        let first = try #require(model.image)
        model.seek(to: 2)
        #expect(model.image == nil && model.frameStage == .loading)
        #expect(model.held?.image === first)
        #expect(model.held?.time == fixture.start.addingTimeInterval(20.5))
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
        try fixture.context.database.moments.delete(
            from: fixture.start.addingTimeInterval(20),
            to: fixture.start.addingTimeInterval(24)
        )
        model.seek(to: 2)
        await model.settled()
        #expect(model.held == nil && model.image == nil)
        #expect(model.frameMessage == "This frame is no longer available.")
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
    }
}

@MainActor @Test func theTimelineMarksScreensWithNoSavedPicture() {
    let pictured = UUID()
    #expect(MomentTimelineTracks.hasPicture(.screen(pictured), in: [pictured]))
    #expect(!MomentTimelineTracks.hasPicture(.screen(UUID()), in: [pictured]))
    #expect(MomentTimelineTracks.hasPicture(.speech(.mic, 1), in: []))
}
