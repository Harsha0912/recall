import AppKit
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallApp
@testable import RecallAudio

@MainActor
private final class ReplayLocalClock {
    var date: Date
    weak var model: TimelinePlayerModel?
    var seen: [(time: Date, saved: Date?, covered: Bool, status: LocalPlayStatus?)] = []
    var stopAfter = 0

    init(_ date: Date) {
        self.date = date
    }

    func tick() async throws -> TimeInterval {
        guard let model else { return 0.25 }
        await model.settled()
        if let time = model.place?.time {
            let picture = model.image == nil ? nil : model.localPicture
            seen.append(
                (time, picture?.capturedAt, picture?.covers(time) ?? true, model.localStatus)
            )
        }
        if seen.count >= stopAfter { model.pause() }
        return 0.25
    }
}

@MainActor
private func replayPlayer(_ clock: ReplayLocalClock, recent: Bool = true) -> TimelinePlayerModel {
    let model = TimelinePlayerModel(
        makeSound: SilentSounds().make,
        gate: PreviewAudioGate(),
        tick: clock.tick,
        now: { clock.date }
    )
    clock.model = model
    if recent { model.configureRecent(seconds: 30) }
    return model
}

private func pausedRun(_ fixture: TimelineFixture) -> CoverageSlot {
    CoverageSlot(
        start: fixture.start.addingTimeInterval(10.8),
        end: fixture.start.addingTimeInterval(11.4),
        state: .blocked(.paused)
    )
}

@MainActor @Test(.timeLimit(.minutes(1)))
func replayShowsALocalOnlyScreenBesideSpeechWithNoTextRow() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(8, seconds: 6)
    _ = try fixture.speech(9, length: 4, segment: tape)
    try await LocalPlayRig.save(
        into: fixture.context,
        at: fixture.start.addingTimeInterval(10),
        runs: [pausedRun(fixture)]
    )
    let clock = ReplayLocalClock(fixture.start.addingTimeInterval(30))
    let model = replayPlayer(clock)
    defer { model.stop() }

    await model.load(items: [], context: fixture.context)
    #expect(model.localDisplays == [1])
    #expect(model.evidence?.frames.flatMap { $0 }.isEmpty == true)

    model.seek(to: 10.2)
    await model.settled()
    #expect(model.frame == nil)
    #expect(model.frameStage == .shown)
    #expect(model.localPicture?.capturedAt == fixture.start.addingTimeInterval(10))
    #expect(try TimelineFixture.color(of: model.image).redComponent > 0.8)
    let saved = fixture.start.addingTimeInterval(10).formatted(date: .abbreviated, time: .standard)
    #expect(model.frameAccessibilityLabel == "Local-only screen frame saved at \(saved)")

    model.seek(to: 10.77)
    await model.settled()
    #expect(model.localPicture?.capturedAt == fixture.start.addingTimeInterval(10.75))
    #expect(try TimelineFixture.color(of: model.image).blueComponent > 0.8)

    model.seek(to: 11)
    await model.settled()
    #expect(model.image == nil)
    #expect(model.localPicture == nil)
    #expect(model.frameStage == .withheld)
    #expect(model.localStatus?.message == "Recording was paused.")

    model.seek(to: 20)
    await model.settled()
    #expect(model.image == nil)
    #expect(model.localStatus == nil)
    #expect(model.frameStage != .withheld)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func silentReplayScrubsALocalOnlyScreenWithNoTranscript() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    try await LocalPlayRig.save(into: fixture.context, at: fixture.start.addingTimeInterval(10))
    let clock = ReplayLocalClock(fixture.start.addingTimeInterval(30))
    let model = replayPlayer(clock)
    defer { model.stop() }

    await model.load(items: [], context: fixture.context)
    #expect(model.canShow)
    #expect(model.hasRecentContent)
    #expect(model.evidence?.selection.periods.isEmpty == true)
    #expect(model.evidence?.selection.length == 30)

    model.seek(to: 10.4)
    await model.settled()
    #expect(model.localPicture?.capturedAt == fixture.start.addingTimeInterval(10))
    #expect(abs((model.localAge ?? 0) - 0.4) < 0.001)
    #expect(try TimelineFixture.color(of: model.image).redComponent > 0.8)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func replayPlaybackNeverShowsAFrameFromAnotherSecond() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    try await LocalPlayRig.save(
        into: fixture.context,
        at: fixture.start.addingTimeInterval(10),
        runs: [pausedRun(fixture)]
    )
    let clock = ReplayLocalClock(fixture.start.addingTimeInterval(30))
    let model = replayPlayer(clock)
    defer { model.stop() }
    await model.load(items: [], context: fixture.context)
    model.seek(to: 9.5)
    clock.stopAfter = 9

    model.play()
    await model.finished()

    #expect(clock.seen.count == 9)
    #expect(clock.seen.allSatisfy { $0.covered })
    let at = { (second: TimeInterval) in
        clock.seen.first { abs($0.time.timeIntervalSince(fixture.start) - second) < 0.01 }
    }
    #expect(at(9.75)?.saved == nil)
    #expect(at(10)?.saved == fixture.start.addingTimeInterval(10))
    #expect(at(10.5)?.saved == fixture.start.addingTimeInterval(10))
    #expect(at(10.75)?.saved == fixture.start.addingTimeInterval(10.75))
    #expect(at(11)?.saved == nil)
    #expect(at(11)?.status == .blocked(.paused))
    #expect(at(11.5)?.saved == nil)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func pausingInsideAThrottledStepChecksThePausedSecond() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    try await LocalPlayRig.save(into: fixture.context, at: fixture.start.addingTimeInterval(9.7))
    let clock = ReplayLocalClock(fixture.start.addingTimeInterval(30))
    let model = replayPlayer(clock)
    defer { model.stop() }
    await model.load(items: [], context: fixture.context)
    model.seek(to: 9.5)
    await model.settled()
    #expect(model.localPicture == nil)
    clock.stopAfter = 2

    model.play()
    await model.finished()
    await model.settled()

    #expect(clock.seen.count == 2)
    #expect(clock.seen.last?.saved == nil)
    #expect(model.localPicture?.capturedAt == fixture.start.addingTimeInterval(9.7))
    #expect(try TimelineFixture.color(of: model.image).redComponent > 0.8)
}

@MainActor
private final class DisplayJoin {
    var armed = true
}

@MainActor
private func secondDisplayDuringLookup(
    _ model: TimelinePlayerModel,
    _ fixture: TimelineFixture,
    asked: TimeInterval
) {
    let join = DisplayJoin()
    let context = fixture.context
    let at = fixture.start.addingTimeInterval(10)
    let when = fixture.start.addingTimeInterval(asked)
    model.beforeLocalLookup = { [weak model] in
        guard join.armed, let model, model.place?.time == when else { return }
        join.armed = false
        _ = try? await LocalPlayRig.save(into: context, at: at, display: 2)
        await model.refreshRecent()
    }
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aLookupDelayedPastADisplayChangeDuringPlaybackIsNeverShown() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    try await LocalPlayRig.save(into: fixture.context, at: fixture.start.addingTimeInterval(10))
    let clock = ReplayLocalClock(fixture.start.addingTimeInterval(30))
    let model = replayPlayer(clock)
    defer { model.stop() }
    await model.load(items: [], context: fixture.context)
    model.seek(to: 9.5)
    await model.settled()
    #expect(model.localDisplays == [1])
    secondDisplayDuringLookup(model, fixture, asked: 10)
    clock.stopAfter = 3

    model.play()
    await model.finished()
    await model.settled()

    #expect(model.localDisplays == [1, 2])
    #expect(clock.seen.count == 3)
    #expect(clock.seen.allSatisfy { $0.saved == nil })
    #expect(clock.seen.last?.status == .ambiguous)
    #expect(model.image == nil)
    #expect(model.localPicture == nil)
    #expect(model.localStatus == .ambiguous)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aLookupDelayedPastADisplayChangeWhilePausedIsNeverShown() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    try await LocalPlayRig.save(into: fixture.context, at: fixture.start.addingTimeInterval(10))
    let clock = ReplayLocalClock(fixture.start.addingTimeInterval(30))
    let model = replayPlayer(clock)
    defer { model.stop() }
    await model.load(items: [], context: fixture.context)
    model.seek(to: 9.5)
    await model.settled()
    secondDisplayDuringLookup(model, fixture, asked: 10.2)

    model.seek(to: 10.2)
    await model.settled()

    #expect(model.localDisplays == [1, 2])
    #expect(model.image == nil)
    #expect(model.localPicture == nil)
    #expect(model.localStatus == .ambiguous)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aStaleScrubNeverLandsOnTheNewSecond() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    try await LocalPlayRig.save(into: fixture.context, at: fixture.start.addingTimeInterval(10))
    let clock = ReplayLocalClock(fixture.start.addingTimeInterval(30))
    let model = replayPlayer(clock)
    defer { model.stop() }
    await model.load(items: [], context: fixture.context)

    model.seek(to: 10.2)
    model.seek(to: 25)
    await model.settled()

    #expect(model.image == nil)
    #expect(model.localPicture == nil)
    #expect(model.localStatus == nil)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func twoDisplaysWithLocalScreensAreNeverGuessedInReplay() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let at = fixture.start.addingTimeInterval(10)
    try await LocalPlayRig.save(into: fixture.context, at: at, display: 1)
    try await LocalPlayRig.save(into: fixture.context, at: at, display: 2)
    let clock = ReplayLocalClock(fixture.start.addingTimeInterval(30))
    let model = replayPlayer(clock)
    defer { model.stop() }
    await model.load(items: [], context: fixture.context)

    model.seek(to: 10.2)
    await model.settled()

    #expect(model.localDisplays == [1, 2])
    #expect(model.image == nil)
    #expect(model.localStatus == .ambiguous)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aDeletedLocalScreenLeavesReplayOnTheNextCheck() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    try await LocalPlayRig.save(into: fixture.context, at: fixture.start.addingTimeInterval(10))
    let clock = ReplayLocalClock(fixture.start.addingTimeInterval(30))
    let model = replayPlayer(clock)
    defer { model.stop() }
    await model.load(items: [], context: fixture.context)
    model.seek(to: 10.2)
    await model.settled()
    #expect(model.localPicture != nil)

    _ = try fixture.context.database.deleteRecords(
        from: fixture.start.addingTimeInterval(9),
        to: fixture.start.addingTimeInterval(12),
        discardPendingIn: try fixture.context.mediaFiles.store().folder
    )
    await model.refreshRecent()
    await model.settled()

    #expect(model.image == nil)
    #expect(model.localPicture == nil)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func selectedTimelineShowsALocalOnlyScreenForASpokenInterval() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(8, seconds: 6)
    let spoken = try fixture.speech(9, length: 4, segment: tape)
    try await LocalPlayRig.save(into: fixture.context, at: fixture.start.addingTimeInterval(10))
    let clock = ReplayLocalClock(fixture.start.addingTimeInterval(3_600))
    let model = replayPlayer(clock, recent: false)
    defer { model.stop() }

    await model.load(items: [spoken], context: fixture.context)
    model.seek(to: 1.3)
    await model.settled()

    #expect(model.frame == nil)
    #expect(model.localPicture?.capturedAt == fixture.start.addingTimeInterval(10))
    #expect(abs((model.localAge ?? 0) - 0.3) < 0.001)
    #expect(try TimelineFixture.color(of: model.image).redComponent > 0.8)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func selectedTimelineWithoutCoverageKeepsItsExistingStage() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(0, app: "Notes")
    _ = try await fixture.movie(10, first: 0xFFFF_0000, second: 0xFF00_00FF)
    let tape = try fixture.recording(8, seconds: 6)
    let spoken = try fixture.speech(9, length: 4, segment: tape)
    let clock = ReplayLocalClock(fixture.start.addingTimeInterval(3_600))
    let model = replayPlayer(clock, recent: false)
    defer { model.stop() }

    await model.load(items: [spoken], context: fixture.context)
    model.seek(to: 1.3)
    await model.settled()

    #expect(model.localDisplays.isEmpty)
    #expect(model.localPicture == nil)
    #expect(model.localStatus == nil)
    #expect(model.frame?.record.capturedAt == fixture.start.addingTimeInterval(10))
    #expect(model.frameAccessibilityLabel?.hasPrefix("Screen frame saved at") == true)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func anOlderLocalScreenDoesNotMakeAnEmptyReplayPlayable() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    try await LocalPlayRig.save(into: fixture.context, at: fixture.start.addingTimeInterval(10))
    let clock = ReplayLocalClock(fixture.start.addingTimeInterval(100))
    let model = replayPlayer(clock)
    defer { model.stop() }

    await model.load(items: [], context: fixture.context)

    #expect(model.localDisplays == [1])
    #expect(!model.hasRecentContent)
    #expect(model.evidence?.selection.stretches.isEmpty == true)
    #expect(model.image == nil)
}
