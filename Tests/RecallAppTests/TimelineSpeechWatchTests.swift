import AppKit
import Foundation
import RecallCore
import RecallKit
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
    settle: Duration = .milliseconds(300)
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
func aMixedSelectionKeepsItsScreenWatchAndQuietSpeechStaysSpeechOnly() async throws {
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
    await model.speechWatched()

    #expect(model.evidence?.frames.first == [])
    #expect(model.frameStage == .speechOnly)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func lateFramesFromTwoDisplaysStayOutOfASelectedSpeech() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(15, app: "Notes")
    let line = try fixture.speech(20, length: 4)
    let model = speechPlayer(fixture, at: 30)
    defer { model.stop() }

    await model.load(items: [line], context: fixture.context)
    try fixture.frameRows([20.5])
    try fixture.frameRows([21], display: 2)
    await model.speechWatched()

    #expect(model.evidence?.frames == [[]])
    model.seek(to: 0.6)
    #expect(model.frameStage == .speechOnly)
}
