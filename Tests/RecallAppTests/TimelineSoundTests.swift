import Foundation
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

@MainActor
private struct SpokenStage {
    let fixture: TimelineFixture
    let model: SearchPanelModel
    let sounds: SilentSounds
    let script: TickScript
    let opening: SearchItem
    let closing: SearchItem
    let session: TimelineSession

    init() async throws {
        let fixture = try TimelineFixture()
        let tape = try fixture.recording(0, seconds: 8)
        let opening = try fixture.speech(0, length: 2, segment: tape, text: "Opening words")
        _ = try fixture.speech(2, length: 4, segment: tape, text: "Unselected words")
        let closing = try fixture.speech(6, length: 2, segment: tape, text: "Closing words")
        let model = SearchPanelModel()
        let sounds = SilentSounds()
        let script = TickScript()
        model.showTimeline([closing, opening], player: script.player(sounds))
        self.fixture = fixture
        self.model = model
        self.sounds = sounds
        self.script = script
        self.opening = opening
        self.closing = closing
        session = try #require(model.timeline)
        try await open()
    }

    var player: TimelinePlayerModel { session.player }

    func open() async throws {
        let model = model
        let session = session
        await player.load(items: session.items, context: fixture.context) {
            model.timeline === session
        }
        try #require(player.evidence?.lines.map(\.text) == ["Opening words", "Closing words"])
    }

    var heard: [TimeInterval] {
        script.times.map { $0.timeIntervalSince(fixture.start) }
    }

    var insideSelection: Bool {
        heard.allSatisfy { (0...2).contains($0) || (6...8).contains($0) }
    }
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineOpensMutedAndKeyboardPlayMovesPicturesAndWordsWithoutSound() async throws {
    let stage = try await SpokenStage()
    defer { stage.fixture.clean() }
    let player = stage.player
    #expect(player.sound == .muted)
    #expect(player.hasSpeech)

    #expect(stage.model.timelineKey(49))
    #expect(player.playing)
    await player.finished()
    #expect(!player.playing)
    #expect(player.offset == player.evidence?.selection.length)
    #expect(stage.sounds.clips.isEmpty)
    #expect(stage.sounds.events.isEmpty)
    #expect(!player.audible)
    #expect(player.silent.isEmpty)
    #expect(stage.heard.contains { $0 < 2 })
    #expect(stage.heard.contains { $0 >= 6 })
    #expect(stage.insideSelection)
    #expect(player.sound == .muted)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineSoundNeedsTheAnswerInTheTimelineAndCancelOrEscapeKeepsItMuted() async throws {
    let stage = try await SpokenStage()
    defer { stage.fixture.clean() }
    let model = stage.model
    let player = stage.player

    player.allowSound()
    #expect(player.sound == .muted)
    player.mute()
    #expect(player.sound == .muted)

    #expect(model.timelineKey(46))
    #expect(player.sound == .asking)
    #expect(model.timelineKey(53))
    #expect(player.sound == .muted)
    #expect(model.timeline === stage.session)

    player.toggleSound()
    #expect(player.sound == .asking)
    player.cancelSound()
    #expect(player.sound == .muted)
    #expect(model.timelineKey(49))
    await player.finished()
    #expect(stage.sounds.clips.isEmpty && stage.sounds.events.isEmpty)

    #expect(model.timelineKey(46))
    #expect(model.timelineKey(36))
    #expect(model.timelineKey(40))
    await player.finished()
    #expect(player.sound == .asking)
    #expect(stage.sounds.clips.isEmpty && stage.sounds.events.isEmpty)

    player.allowSound()
    #expect(player.sound == .on)
    player.seek(to: 0)
    #expect(model.timelineKey(49))
    await player.finished()
    #expect(stage.sounds.events == [.play(0, 0), .stop(0), .play(1, 0), .stop(1)])
    #expect(stage.sounds.sounding.isEmpty)
    #expect(stage.insideSelection)

    #expect(model.timelineKey(53))
    #expect(model.timeline == nil)
    #expect(player.sound == .muted)
    #expect(stage.sounds.sounding.isEmpty)

    let again = TickScript()
    let quiet = SilentSounds()
    model.showTimeline(stage.session.items, player: again.player(quiet))
    let reopened = try #require(model.timeline)
    await reopened.player.load(items: reopened.items, context: stage.fixture.context)
    #expect(reopened.player.sound == .muted)
    #expect(model.timelineKey(49))
    await reopened.player.finished()
    #expect(quiet.clips.isEmpty && quiet.events.isEmpty)
    reopened.player.stop()
}

@MainActor @Test(.timeLimit(.minutes(1)))
func mutingWhilePlayingStopsTheSoundAtOnceAndKeepsTimeMoving() async throws {
    let stage = try await SpokenStage()
    defer { stage.fixture.clean() }
    let model = stage.model
    let player = stage.player
    player.consentToSound()
    #expect(player.sound == .on)

    var soundingAtMute: Set<Int>?
    stage.script.onTick = { count in
        guard count == 3 else { return }
        #expect(model.timelineKey(46))
        soundingAtMute = stage.sounds.sounding
    }
    #expect(model.timelineKey(49))
    await player.finished()
    #expect(soundingAtMute == [])
    #expect(player.sound == .muted)
    #expect(stage.sounds.clips.count == 1)
    #expect(stage.sounds.events == [.play(0, 0), .stop(0)])
    #expect(player.offset == player.evidence?.selection.length)
    #expect(stage.heard.contains { $0 >= 6 })
    #expect(stage.insideSelection)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func turningSoundOnRereadsTheRecordsFirst() async throws {
    let stage = try await SpokenStage()
    defer { stage.fixture.clean() }
    let model = stage.model
    let player = stage.player
    guard case .audio(var record) = stage.opening.source else {
        Issue.record("Expected speech")
        return
    }
    record.speaker = "Speaker 2"
    let database = stage.fixture.context.database
    var renamed: Int?

    stage.script.onTick = { count in
        if count == 2 { renamed = try? database.transcripts.updateSpeakers(of: [record]) }
        if count == 3 {
            player.askForSound()
            player.allowSound()
        }
    }
    #expect(model.timelineKey(49))
    await player.finished()
    #expect(renamed == 1)
    #expect(stage.script.count >= 3)
    #expect(stage.sounds.clips.isEmpty)
    #expect(stage.sounds.events.isEmpty)
    #expect(player.evidence?.lines.map(\.text) == ["Closing words"])
    #expect(player.evidence?.unavailable.map(\.reason) == [.changed])
    #expect(player.sound == .on)
    #expect(!player.playing)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aTimelineThatLosesItsSelectionSaysSoInsteadOfGoingBlank() async throws {
    let stage = try await SpokenStage()
    defer { stage.fixture.clean() }
    let player = stage.player
    var held = true
    await player.load(items: stage.session.items, context: stage.fixture.context) { held }
    #expect(player.canShow)
    #expect(player.notice == nil)
    held = false
    #expect(!player.canShow)
    #expect(player.notice == "Recall can’t show this timeline right now.")
    #expect(stage.model.timelineKey(49))
    #expect(!player.playing)
    #expect(player.notice == "Recall can’t show this timeline right now.")
    #expect(player.sound == .muted)
}
