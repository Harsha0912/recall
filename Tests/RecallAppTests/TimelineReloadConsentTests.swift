import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallApp
@testable import RecallAudio

@MainActor
private final class ReloadHook {
    var action: (() -> Void)?
    var fired = false
    var allowed = true
}

@MainActor
private struct ReloadStage {
    let fixture: TimelineFixture
    let panel: SearchPanelModel
    let sounds: SilentSounds
    let player: TimelinePlayerModel
    let hook: ReloadHook
    let session: TimelineSession
    let opening: SearchItem

    init() async throws {
        let fixture = try TimelineFixture()
        let tape = try fixture.recording(0, seconds: 8)
        let opening = try fixture.speech(0, length: 2, segment: tape, text: "Opening words")
        let closing = try fixture.speech(6, length: 2, segment: tape, text: "Closing words")
        let panel = SearchPanelModel()
        panel.update(audioState("Audio: mic recording, system off, 0 clips saved"), search: nil)
        let sounds = SilentSounds()
        let script = TickScript()
        let clock = GateClock()
        let gate = PreviewAudioGate(clock: { clock.now })
        let player = TimelinePlayerModel(makeSound: sounds.make, gate: gate, tick: script.tick)
        script.model = player
        panel.showTimeline([closing, opening], player: player)
        let session = try #require(panel.timeline)
        let hook = ReloadHook()
        await player.load(items: session.items, context: fixture.context) {
            if let action = hook.action, player.loading, player.evidence == nil {
                hook.action = nil
                hook.fired = true
                action()
            }
            return hook.allowed && panel.timeline === session
        }
        try #require(player.hasSpeech)
        self.fixture = fixture
        self.panel = panel
        self.sounds = sounds
        self.player = player
        self.hook = hook
        self.session = session
        self.opening = opening
    }

    @discardableResult
    func reloadWhile(_ action: @escaping () -> Void) async throws -> SoundPlan? {
        player.consentToSound()
        try #require(player.sound == .on)
        let approved = player.soundPlan
        guard case .audio(var record) = opening.source else {
            Issue.record("Expected speech")
            return nil
        }
        record.speaker = "Speaker 2"
        try #require(try fixture.context.database.transcripts.updateSpeakers(of: [record]) == 1)
        hook.action = action
        #expect(panel.timelineKey(49))
        await player.finished()
        #expect(hook.fired)
        #expect(sounds.events.isEmpty)
        return approved
    }
}

@MainActor @Test(.timeLimit(.minutes(1)))
func soundKeysDuringAReloadDoNothingAndTheUnchangedApprovalStillPlays() async throws {
    let stage = try await ReloadStage()
    defer { stage.fixture.clean() }
    let player = stage.player
    var seenDuringReload: TimelinePlayerModel.Sound?

    let approved = try await stage.reloadWhile {
        _ = stage.panel.timelineKey(46)
        seenDuringReload = player.sound
        _ = stage.panel.timelineKey(46)
    }

    #expect(seenDuringReload == .muted)
    #expect(approved != nil)
    #expect(player.sound == .on && player.soundPlan == approved)
    #expect(player.evidence?.unavailable.map(\.reason) == [.changed])
    player.seek(to: 0)
    #expect(stage.panel.timelineKey(49))
    await player.finished()
    #expect(player.sound == .on)
    #expect(stage.sounds.events == [.play(0, 0), .stop(0)])
}

@MainActor @Test(.timeLimit(.minutes(1)))
func escapeOrLostAccessDuringAReloadNeverBringsSoundBack() async throws {
    let closing = try await ReloadStage()
    defer { closing.fixture.clean() }
    try await closing.reloadWhile { _ = closing.panel.timelineKey(53) }
    #expect(closing.panel.timeline == nil)
    #expect(closing.player.sound == .muted && closing.player.soundPlan == nil)

    let locked = try await ReloadStage()
    defer { locked.fixture.clean() }
    try await locked.reloadWhile { locked.hook.allowed = false }
    #expect(!locked.player.canShow)
    #expect(locked.player.sound == .muted && locked.player.soundPlan == nil)
    #expect(!locked.player.audible)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aPlanThatChangesDuringAReloadAsksBeforeAnySound() async throws {
    let stage = try await ReloadStage()
    defer { stage.fixture.clean() }
    let player = stage.player

    try await stage.reloadWhile {
        stage.panel.update(
            audioState("Audio: mic recording, system recording, 0 clips saved"),
            search: nil
        )
    }
    player.seek(to: 0)
    #expect(stage.panel.timelineKey(49))
    await player.finished()

    #expect(stage.sounds.events.isEmpty)
    #expect(!player.playing && !player.audible)
    #expect(player.sound == .asking)
    #expect(player.soundPlan?.warning == [micPauses, systemPauses])
}
