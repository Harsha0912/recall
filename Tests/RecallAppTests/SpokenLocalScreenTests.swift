import AppKit
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallApp

@MainActor @Test(.timeLimit(.minutes(1)))
func spokenDetailShowsALocalOnlyScreenWithItsAgeAndReason() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let tape = try fixture.recording(8, seconds: 6)
    let spoken = try fixture.speech(9, length: 4, segment: tape)
    let paused = CoverageSlot(
        start: fixture.start.addingTimeInterval(10.8),
        end: fixture.start.addingTimeInterval(11.4),
        state: .blocked(.paused)
    )
    try await LocalPlayRig.save(
        into: context,
        at: fixture.start.addingTimeInterval(10),
        runs: [paused]
    )
    #expect(try context.database.video.frames(from: fixture.start, to: fixture.start + 20).isEmpty)
    let model = MomentDetailModel()

    await model.load(item: spoken, context: context, now: fixture.start.addingTimeInterval(3_600))
    await model.settled()
    #expect(model.screen?.frames.isEmpty == true)

    model.seek(to: 1)
    await model.settled()
    #expect(model.screenFrame == nil)
    #expect(model.localPicture?.capturedAt == fixture.start.addingTimeInterval(10))
    #expect(try TimelineFixture.color(of: model.image).redComponent > 0.8)
    let saved = fixture.start.addingTimeInterval(10).formatted(date: .abbreviated, time: .standard)
    #expect(model.screenAccessibilityLabel == "Local-only screen frame saved at \(saved)")

    model.seek(to: 1.77)
    await model.settled()
    #expect(model.localPicture?.capturedAt == fixture.start.addingTimeInterval(10.75))
    #expect(try TimelineFixture.color(of: model.image).blueComponent > 0.8)

    model.seek(to: 2)
    await model.settled()
    #expect(model.localPicture == nil)
    #expect(model.image == nil)
    #expect(model.previewMessage == "Recording was paused.")

    model.seek(to: 3.5)
    await model.settled()
    #expect(model.image == nil)
    #expect(model.previewMessage == nil)

    model.stop()
    #expect(model.localPicture == nil)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func spokenDetailShowsALocalFrameSavedJustBeforeTheSpeech() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(8, seconds: 6)
    let spoken = try fixture.speech(9, length: 4, segment: tape)
    try await LocalPlayRig.save(into: fixture.context, at: fixture.start.addingTimeInterval(8.75))
    let model = MomentDetailModel()

    await model.load(
        item: spoken,
        context: fixture.context,
        now: fixture.start.addingTimeInterval(3_600)
    )
    model.seek(to: 0)
    await model.settled()

    #expect(model.localPicture?.capturedAt == fixture.start.addingTimeInterval(8.75))
    #expect(model.localPicture?.confirmed == false)
    #expect(abs((model.screenAge ?? 0) - 0.25) < 0.001)
    #expect(try TimelineFixture.color(of: model.image).redComponent > 0.8)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func spokenDetailWithoutCoverageKeepsItsExistingText() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(8, seconds: 6)
    let spoken = try fixture.speech(9, length: 4, segment: tape)
    let model = MomentDetailModel()

    await model.load(
        item: spoken,
        context: fixture.context,
        now: fixture.start.addingTimeInterval(3_600)
    )
    model.seek(to: 1)
    await model.settled()

    #expect(model.localPicture == nil)
    #expect(model.image == nil)
    #expect(model.previewMessage == nil)
}
