import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallScreen
import RecallStorage
import Testing

@testable import RecallApp
@testable import RecallAudio

private let red: UInt32 = 0xFFFF_0000

@MainActor
private func waitUntil(_ done: () -> Bool) async throws {
    for _ in 0..<300 where !done() {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(done())
}

@MainActor
private func speechPlayer(
    _ fixture: TimelineFixture,
    at offset: TimeInterval,
    sounds: SilentSounds = SilentSounds(),
    settle: Duration = .milliseconds(300),
    backoff: Duration = .milliseconds(50)
) -> TimelinePlayerModel {
    TimelinePlayerModel(
        makeSound: sounds.make,
        gate: PreviewAudioGate(),
        tick: {
            try await Task.sleep(for: .milliseconds(5))
            return 0
        },
        refreshDelay: .milliseconds(20),
        watchWindow: (.milliseconds(100), settle),
        speechBackoff: backoff,
        now: { fixture.start.addingTimeInterval(offset) }
    )
}

@MainActor @Test(.timeLimit(.minutes(1)))
func selectedRecentSpeechPicksUpALateFrameWithoutInterruptingSound() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(15, app: "Notes")
    let tape = try fixture.recording(20, seconds: 4)
    let line = try fixture.speech(20, length: 4, segment: tape)
    let sounds = SilentSounds()
    let model = speechPlayer(fixture, at: 30, sounds: sounds, settle: .seconds(30))
    defer { model.stop() }

    await model.load(items: [line], context: fixture.context)
    #expect(model.evidence?.saving == [])
    #expect(model.evidence?.frames == [[]])
    model.seek(to: 0.6)
    #expect(model.frameStage == .speechOnly)
    model.consentToSound()
    model.play()
    try await waitUntil { sounds.sounding == [0] }

    try await fixture.movie(20.5, first: red, second: red)
    try await waitUntil { model.frameStage == .shown }

    #expect(model.frame?.record.capturedAt == fixture.start.addingTimeInterval(20.5))
    #expect(try TimelineFixture.color(of: model.image).redComponent > 0.8)
    #expect(model.playing)
    #expect(sounds.events.count == 1 && sounds.sounding == [0])
    #expect(model.evidence?.lines.map(\.source) == [try timelineSource(line)])
    #expect(model.evidence?.selection.length == 4)
    #expect(model.evidence?.saving == [])
    model.pause()
    #expect(sounds.sounding.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func olderSpeechIsNotWatchedForLateFrames() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(15, app: "Notes")
    let line = try fixture.speech(20, length: 4)
    let model = speechPlayer(fixture, at: 24 + TimelineEvidence.recentLimit)
    defer { model.stop() }

    await model.load(items: [line], context: fixture.context)
    try fixture.frameRows([20.5, 21])
    try await Task.sleep(for: .milliseconds(200))
    await model.speechWatched()

    #expect(model.evidence?.frames == [[]])
    model.seek(to: 0.6)
    #expect(model.frameStage == .speechOnly)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aMixedSelectionOpensWithOnlyItsScreenSavingAndQuietSpeechStaysSpeechOnly() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let spoken = try fixture.speech(20, length: 2)
    let recent = try fixture.moment(40, updated: 43, app: "Slides")
    let model = speechPlayer(fixture, at: 50)
    defer { model.stop() }

    await model.load(items: [recent, spoken], context: fixture.context)
    #expect(model.evidence?.saving == [1])
    model.seek(toLine: try timelineSource(spoken))
    #expect(model.frameStage == .speechOnly && !model.canCheckAgain)
    try await Task.sleep(for: .milliseconds(500))

    #expect(model.evidence?.saving.contains(0) == false)
    #expect(model.evidence?.frames.first == [])
    #expect(model.frameStage == .speechOnly)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func lateFramesFromTwoDisplaysStayOutOfASelectedSpeech() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(15, app: "Notes")
    let line = try fixture.speech(20, length: 4)
    let segment = FrameRecorder.segmentDuration(environment: ProcessInfo.processInfo.environment)
    let since = min(segment + 0.3, TimelineEvidence.recentLimit) - 0.2
    let model = speechPlayer(fixture, at: 24 + since)
    defer { model.stop() }

    await model.load(items: [line], context: fixture.context)
    try fixture.frameRows([20.5])
    try fixture.frameRows([21], display: 2)
    await model.speechWatched()

    #expect(model.evidence?.frames == [[]])
    model.seek(to: 0.6)
    #expect(model.frameStage == .speechOnly)
}

@MainActor
private final class Access {
    var open = true
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aSelectedSpeechStillFindsAFrameSavedAfterTheQuickWatch() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(15, app: "Notes")
    let line = try fixture.speech(20, length: 4)
    let model = speechPlayer(fixture, at: 30, settle: .milliseconds(100))
    defer { model.stop() }

    await model.load(items: [line], context: fixture.context)
    try await Task.sleep(for: .milliseconds(400))
    model.seek(to: 0.6)
    #expect(model.frameStage == .speechOnly)
    try fixture.frameRows([20.5])
    try await waitUntil { model.frame != nil }

    #expect(model.frame?.record.capturedAt == fixture.start.addingTimeInterval(20.5))
    #expect(model.evidence?.saving == [])
    #expect(model.evidence?.selection.length == 4)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aSelectedSpeechNoticesAFrameReplacedUnderTheSameRowID() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(15, app: "Notes")
    try fixture.frameRows([20.5])
    let line = try fixture.speech(20, length: 4)
    let model = speechPlayer(fixture, at: 30)
    defer { model.stop() }
    func saved() -> [TimeInterval] {
        (model.evidence?.frames.first ?? []).map {
            $0.record.capturedAt.timeIntervalSince(fixture.start)
        }
    }

    await model.load(items: [line], context: fixture.context)
    #expect(saved() == [20.5])
    let replaced = model.evidence?.frames.first?.first?.record.id
    try await Task.sleep(for: .milliseconds(150))
    try fixture.context.database.video.deleteFrames(
        from: fixture.start.addingTimeInterval(20.4),
        to: fixture.start.addingTimeInterval(20.6)
    )
    try fixture.frameRows([21])

    try await waitUntil { saved() == [21] }
    #expect(model.evidence?.frames.first?.first?.record.id == replaced)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aSelectedSpeechDropsAFrameOnceAnAwayStretchCrossesItsLink() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(15, app: "Notes")
    try fixture.frameRows([20.5])
    let line = try fixture.speech(20, length: 4)
    let model = speechPlayer(fixture, at: 30)
    defer { model.stop() }

    await model.load(items: [line], context: fixture.context)
    model.seek(to: 0.6)
    #expect(model.frame?.record.capturedAt == fixture.start.addingTimeInterval(20.5))
    try fixture.context.database.moments.recordAway(
        from: fixture.start.addingTimeInterval(17),
        to: fixture.start.addingTimeInterval(19)
    )

    try await waitUntil { model.evidence?.frames.first?.isEmpty == true }
    #expect(model.frame == nil)
    #expect(model.frameStage == .speechOnly)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aSelectedSpeechStopsWatchingWhenAccessEnds() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(15, app: "Notes")
    let line = try fixture.speech(20, length: 4)
    let access = Access()
    let model = speechPlayer(fixture, at: 30)
    defer { model.stop() }

    await model.load(items: [line], context: fixture.context, canAccess: { access.open })
    #expect(model.evidence != nil)
    access.open = false
    await model.speechWatched()

    #expect(model.evidence == nil)
    try fixture.frameRows([20.5])
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.evidence == nil)
}
