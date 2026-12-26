import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallApp
@testable import RecallAudio
@testable import RecallStorage

@MainActor
private final class ReplayDial {
    var date: Date
    var duringRefresh: (@MainActor () -> Void)?

    init(_ date: Date) {
        self.date = date
    }

    func now() -> Date {
        let moment = date
        let action = duringRefresh
        duringRefresh = nil
        action?()
        return moment
    }
}

@MainActor
private final class ReplayWatch {
    weak var player: TimelinePlayerModel?
    var ticks = 0
    var soundingBefore: Bool?
    var soundingAfter: Bool?
    var stale: Date?
    var silent: Set<TimelineSource>?
}

@MainActor
private func dialedPlayer(_ dial: ReplayDial, seconds: TimeInterval = 30) -> TimelinePlayerModel {
    let model = TimelinePlayerModel(
        makeSound: SilentSounds().make,
        gate: PreviewAudioGate(),
        tick: TickScript().tick,
        now: dial.now
    )
    model.configureRecent(seconds: seconds)
    return model
}

@MainActor @Test
func aReplayRefreshThatFailsStopsDecodedSoundAndSaysItIsStale() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(8, seconds: 8)
    _ = try fixture.speech(10, length: 4, segment: tape)
    _ = try fixture.moment(0, updated: 29)
    let dial = ReplayDial(fixture.start.addingTimeInterval(30))
    let sounds = SilentSounds()
    let watch = ReplayWatch()
    let storage = fixture.context.database.database
    let model = TimelinePlayerModel(
        makeSound: sounds.make,
        gate: PreviewAudioGate(),
        tick: {
            await Task.yield()
            watch.ticks += 1
            if watch.ticks == 2 {
                watch.soundingBefore = !sounds.sounding.isEmpty
                try storage.locked { _ = try storage.prepare("DROP TABLE moments").step() }
                await watch.player?.refreshRecent(evenCovered: true)
                watch.soundingAfter = !sounds.sounding.isEmpty
                watch.stale = watch.player?.staleSince
                watch.player?.pause()
            }
            return 0.25
        },
        now: dial.now
    )
    watch.player = model
    model.configureRecent(seconds: 30)
    defer { model.stop() }

    await model.load(items: [], context: fixture.context)
    model.setReplayCovered(true)
    model.seek(to: 10)
    model.consentToSound()
    await model.finished()

    #expect(watch.ticks == 2)
    #expect(watch.soundingBefore == true)
    #expect(watch.soundingAfter == false)
    #expect(watch.stale == dial.date)
    #expect(model.canShow)
}

@MainActor @Test
func aReplayRefreshOvertakenWhileItReadsLeavesTheWindowAlone() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(5, updated: 9)
    let dial = ReplayDial(fixture.start.addingTimeInterval(30))
    let model = dialedPlayer(dial)
    defer { model.stop() }
    await model.load(items: [], context: fixture.context)
    let shown = try #require(model.window)

    dial.date = fixture.start.addingTimeInterval(34)
    dial.duringRefresh = { model.setReplayCovered(true) }
    await model.refreshRecent()

    let acted = dial.duringRefresh == nil
    #expect(acted)
    #expect(model.window == shown)
    #expect(model.clock == fixture.start.addingTimeInterval(30))
}

@MainActor @Test
func aScrubDuringALiveReplayRefreshKeepsItsPosition() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(5, updated: 9)
    let dial = ReplayDial(fixture.start.addingTimeInterval(30))
    let model = dialedPlayer(dial)
    defer { model.stop() }
    await model.load(items: [], context: fixture.context)
    try #require(model.isLive)

    dial.date = fixture.start.addingTimeInterval(36)
    dial.duringRefresh = { model.seek(to: 10) }
    await model.refreshRecent()

    let acted = dial.duringRefresh == nil
    #expect(acted)
    #expect(!model.isLive)
    #expect(model.clock == fixture.start.addingTimeInterval(10))
    #expect(model.window?.end == fixture.start.addingTimeInterval(30))
}

@MainActor @Test
func speechSavedLongAfterItWasSaidStillReachesAnOpenReplay() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let dial = ReplayDial(fixture.start.addingTimeInterval(300))
    let model = dialedPlayer(dial, seconds: 300)
    defer { model.stop() }
    await model.load(items: [], context: fixture.context)
    try #require(model.evidence?.lines.isEmpty == true)

    let tape = try fixture.recording(98, seconds: 8)
    let late = try timelineSource(try fixture.speech(100, length: 4, segment: tape))
    dial.date = fixture.start.addingTimeInterval(361)
    await model.refreshRecent()

    #expect(model.window?.end == dial.date)
    #expect(model.evidence?.lines.map(\.source) == [late])
}

@MainActor @Test
func aWiderReplayShowsWhatWasSavedBeforeTheNarrowOneBegan() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let early = try timelineSource(try fixture.moment(10, updated: 12))
    let dial = ReplayDial(fixture.start.addingTimeInterval(300))
    let model = dialedPlayer(dial)
    defer { model.stop() }
    await model.load(items: [], context: fixture.context)
    try #require(model.evidence?.lines.isEmpty == true)

    model.chooseSpan(300)
    await model.finished()

    #expect(model.window?.start == fixture.start)
    #expect(model.evidence?.lines.map(\.source) == [early])
}

@MainActor @Test
func speechWithoutReadableAudioStaysMarkedAcrossAReplayRefresh() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(8, seconds: 8)
    let spoken = try timelineSource(try fixture.speech(10, length: 4, segment: tape))
    let dial = ReplayDial(fixture.start.addingTimeInterval(30))
    let sounds = SilentSounds()
    let watch = ReplayWatch()
    let model = TimelinePlayerModel(
        makeSound: sounds.make,
        gate: PreviewAudioGate(),
        tick: {
            await Task.yield()
            watch.ticks += 1
            await watch.player?.refreshRecent(evenCovered: true)
            watch.silent = watch.player?.silent
            watch.player?.pause()
            return 0.25
        },
        now: dial.now
    )
    watch.player = model
    model.configureRecent(seconds: 30)
    defer { model.stop() }
    await model.load(items: [], context: fixture.context)
    model.setReplayCovered(true)
    try fixture.context.mediaFiles.store().delete(tape.file)

    model.seek(to: 10)
    model.consentToSound()
    await model.finished()

    #expect(watch.ticks == 1)
    #expect(watch.silent == [spoken])
    #expect(sounds.events.isEmpty)
    #expect(model.hasSpeech)
}
