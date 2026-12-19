import AppKit
import Foundation
import RecallCore
import RecallScreen
import RecallStorage
import Testing

@testable import RecallApp

@MainActor
private func openWithOneLocalScreen(
    _ fixture: TimelineFixture,
    secondDisplay: Bool
) async throws -> (model: MomentDetailModel, checks: Int) {
    let context = fixture.context
    let tape = try fixture.recording(8, seconds: 6)
    let spoken = try fixture.speech(9, length: 4, segment: tape)
    try await LocalPlayRig.save(into: context, at: fixture.start.addingTimeInterval(10))
    let segment = FrameRecorder.segmentDuration(environment: ProcessInfo.processInfo.environment)
    let model = MomentDetailModel()
    var checks = 0

    await model.load(
        item: spoken,
        context: context,
        now: fixture.start.addingTimeInterval(13 + segment + 27),
        wait: { _ in
            checks += 1
            model.seek(to: 1)
            await model.settled()
            #expect(model.localPicture?.capturedAt == fixture.start.addingTimeInterval(10))
            #expect(try TimelineFixture.color(of: model.image).redComponent > 0.8)
            guard secondDisplay else { return }
            try await LocalPlayRig.save(
                into: context,
                at: fixture.start.addingTimeInterval(10),
                display: 2
            )
        }
    )
    await model.settled()
    return (model, checks)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func spokenDetailKeepsItsLocalScreenWhenNoOtherDisplayAppears() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }

    let (model, checks) = try await openWithOneLocalScreen(fixture, secondDisplay: false)
    defer { model.stop() }

    #expect(checks == 1)
    #expect(!model.waitingForFrames)
    #expect(model.localPicture?.capturedAt == fixture.start.addingTimeInterval(10))
    #expect(try TimelineFixture.color(of: model.image).redComponent > 0.8)
    #expect(model.previewMessage == nil)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func spokenDetailDropsAOneDisplayScreenWhenASecondDisplayAppearsWhileOpen() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }

    let (model, checks) = try await openWithOneLocalScreen(fixture, secondDisplay: true)
    defer { model.stop() }

    #expect(checks == 1)
    #expect(!model.waitingForFrames)
    #expect(model.localPicture == nil)
    #expect(model.image == nil)
    #expect(model.screenAccessibilityLabel == nil)
    #expect(model.previewMessage == LocalPlayStatus.ambiguous.message)
}
