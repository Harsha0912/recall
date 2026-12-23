import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallScreen
import Testing

@testable import RecallApp
@testable import RecallStorage

@MainActor @Test(.timeLimit(.minutes(10)))
func spokenDetailHidesItsPictureWhenALaterCheckFails() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(0, app: "Notes")
    try await fixture.movie(10, first: 0xFFFF_0000, second: 0xFF00_00FF)
    let tape = try fixture.recording(8, seconds: 6)
    let spoken = try fixture.speech(9, length: 4, segment: tape)
    let segment = FrameRecorder.segmentDuration(environment: ProcessInfo.processInfo.environment)
    let storage = fixture.context.database.database
    let model = MomentDetailModel()
    defer { model.stop() }
    var checks = 0

    await model.load(
        item: spoken,
        context: fixture.context,
        now: fixture.start.addingTimeInterval(13 + segment + 27),
        wait: { _ in
            checks += 1
            model.seek(to: 1.2)
            await model.settled()
            #expect(model.screenFrame != nil && model.image != nil)
            try storage.locked { _ = try storage.prepare("DROP TABLE away").step() }
        }
    )
    await model.settled()

    #expect(checks == 1)
    #expect(model.image == nil)
    #expect(model.screenFrame == nil && model.screen == nil)
    #expect(model.screenAccessibilityLabel == nil)
    #expect(!model.waitingForFrames && !model.frameLoading)
    #expect(model.previewMessage == "The screen for this speech is no longer available.")
}

@MainActor @Test(.timeLimit(.minutes(10)))
func spokenDetailOfAnInstantTranscriptSaysThereIsNoFrame() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let spoken = try fixture.speech(9, length: 0)
    let model = MomentDetailModel()
    defer { model.stop() }

    await model.load(
        item: spoken,
        context: fixture.context,
        now: fixture.start.addingTimeInterval(10),
        wait: { _ in Issue.record("An instant has no frames to wait for") }
    )

    try #require(!model.loading && model.message == nil)
    #expect(model.previewMessage == "No saved frame during this speech.")
    #expect(!model.waitingForFrames && model.screen == nil)
}
