import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallApp
@testable import RecallAudio

@MainActor
private final class Access {
    var on = true
}

@MainActor
private struct RecentStage {
    let fixture: TimelineFixture
    let panel: SearchPanelController
    let model: SearchPanelModel
    let sounds: SilentSounds
    let script: TickScript
    let clock: GateClock
    let access: Access
    let gate: PreviewAudioGate
    let session: TimelineSession

    init(_ line: String?) async throws {
        let fixture = try TimelineFixture()
        let tape = try fixture.recording(8, seconds: 8)
        _ = try fixture.speech(10, length: 4, segment: tape)
        let panel = SearchPanelController()
        let model = try #require(
            panel.prepare(search: fixture.panel.search, state: audioState(line))
        )
        let sounds = SilentSounds()
        let script = TickScript(step: 0.5)
        let clock = GateClock()
        let access = Access()
        let gate = PreviewAudioGate(clock: { clock.now })
        let wall = fixture.start.addingTimeInterval(30)
        let player = TimelinePlayerModel(
            makeSound: sounds.make,
            gate: gate,
            tick: script.tick,
            now: { wall }
        )
        script.model = player
        let session = try #require(model.showRecent(player: player))
        await player.load(
            items: [],
            context: fixture.context,
            canAccess: model.gate(session) { access.on }
        )
        try #require(player.isLive && player.hasSpeech)
        self.fixture = fixture
        self.panel = panel
        self.model = model
        self.sounds = sounds
        self.script = script
        self.clock = clock
        self.access = access
        self.gate = gate
        self.session = session
    }

    var player: TimelinePlayerModel { session.player }

    func status(_ line: String?, _ control: RecordingState = RecordingState()) {
        model.update(audioState(line, control), search: fixture.panel.search)
    }

    func ask() -> [String]? {
        #expect(panel.handle(46))
        #expect(player.sound == .asking)
        return player.soundPlan?.warning
    }

    func close() {
        model.closeTimeline()
        fixture.clean()
    }
}

@MainActor @Test func everyRecentReplayEntryReadsTheLiveAudioStatus() throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let panel = SearchPanelController()
    let model = try #require(
        panel.prepare(
            search: fixture.panel.search,
            state: audioState("Audio: mic recording, system off, 0 clips saved")
        )
    )
    panel.enterRecent()
    let session = try #require(model.timeline)
    #expect(session.isRecent)
    #expect(session.player.audio() == AudioCapture(recording: [.mic], unknown: []))

    model.update(
        audioState("Audio: mic recording, system recording, 0 clips saved"),
        search: fixture.panel.search
    )
    #expect(session.player.audio() == AudioCapture(recording: [.mic, .system], unknown: []))
    model.update(audioState(nil), search: fixture.panel.search)
    #expect(session.player.audio() == .unknown)
    model.closeTimeline()
}

@MainActor @Test(.timeLimit(.minutes(1)))
func recentReplayWarningWaitsAgainWhenAStreamStartsWhileItShows() async throws {
    let stage = try await RecentStage("Audio: mic recording, system off, 0 clips saved")
    defer { stage.close() }
    let player = stage.player

    #expect(stage.ask() == [micPauses])
    stage.status("Audio: mic recording, system recording, 0 clips saved")
    player.allowSound()
    #expect(player.sound == .asking && !player.playing)
    #expect(player.soundPlan?.warning == [micPauses, systemPauses])
    #expect(stage.sounds.events.isEmpty)

    stage.script.onTick = { if $0 == 2 { player.pause() } }
    player.allowSound()
    #expect(player.sound == .on && player.playing)
    await player.finished()
    #expect(stage.sounds.events.first == .play(0, 0))
    #expect(
        player.soundPlan?.status == [
            "Microphone paused while Recall plays sound",
            "System audio paused while Recall plays sound",
        ]
    )
}

@MainActor @Test(.timeLimit(.minutes(1)))
func recentReplayStopsSoundWhenAnUnknownStreamStartsRecording() async throws {
    let stage = try await RecentStage(
        "Audio: mic recording, system waiting to retry (no display), 0 clips saved"
    )
    defer { stage.close() }
    let player = stage.player
    #expect(stage.ask() == [micPauses, systemDoubtPauses])

    var heardDuringSound: Bool?
    stage.script.onTick = { count in
        guard count == 3 else { return }
        heardDuringSound = micHeard(stage.gate, at: stage.clock.now)
        stage.status("Audio: mic recording, system recording, 0 clips saved")
    }
    player.allowSound()
    #expect(player.playing)
    await player.finished()

    #expect(heardDuringSound == false)
    #expect(stage.sounds.events == [.play(0, 0), .stop(0)])
    #expect(!player.playing && !player.audible)
    #expect(player.sound == .asking)
    #expect(player.soundPlan?.warning == [micPauses, systemPauses])
    stage.clock.advance(.seconds(10))
    #expect(micHeard(stage.gate, at: stage.clock.now))
}

@MainActor @Test(.timeLimit(.minutes(1)))
func recentReplayStopsSoundWhenSystemAudioStopsLeavingRecallOut() async throws {
    let stage = try await RecentStage("Audio: mic recording, system recording, 0 clips saved")
    defer { stage.close() }
    let player = stage.player
    stage.gate.systemLeavesOutRecall(from: stage.clock.now)
    #expect(stage.ask() == [micPauses, systemKeeps, leaveOutLapses])

    var heardDuringSound: Bool?
    stage.script.onTick = { count in
        guard count == 3 else { return }
        heardDuringSound = micHeard(stage.gate, at: stage.clock.now)
        stage.gate.systemLeavesOutRecall(from: nil)
    }
    player.allowSound()
    await player.finished()

    #expect(heardDuringSound == false)
    #expect(stage.sounds.events == [.play(0, 0), .stop(0)])
    #expect(!player.playing && !player.audible)
    #expect(player.sound == .asking)
    #expect(player.soundPlan?.warning == [micPauses, systemPauses])
    stage.clock.advance(.seconds(10))
    #expect(micHeard(stage.gate, at: stage.clock.now))
}

@MainActor @Test(.timeLimit(.minutes(1)))
func recentReplayKeepsRecordingControlAndSoundConsentApart() async throws {
    let stage = try await RecentStage("Audio: mic recording, system off, 0 clips saved")
    defer { stage.close() }
    let player = stage.player
    #expect(stage.ask() == [micPauses])

    var audibleAfterPause: Bool?
    stage.script.onTick = { count in
        if count == 2 {
            stage.status("Audio: mic recording, system off, 0 clips saved", .init(paused: true))
        }
        if count == 3 { audibleAfterPause = player.audible }
        if count == 4 {
            stage.status("Audio: mic off, system off, 0 clips saved", .init(paused: true))
        }
    }
    player.allowSound()
    await player.finished()

    #expect(audibleAfterPause == true)
    #expect(stage.sounds.events == [.play(0, 0), .stop(0)])
    #expect(player.sound == .asking && !player.playing)
    #expect(player.soundPlan?.warning == ["Recall is not recording audio right now."])
    #expect(stage.model.paused)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func losingAccessWhileRecentSoundPlaysClosesItAndFreesTheGate() async throws {
    let stage = try await RecentStage("Audio: mic recording, system off, 0 clips saved")
    defer { stage.close() }
    let player = stage.player
    #expect(stage.ask() == [micPauses])

    stage.script.onTick = { if $0 == 3 { stage.access.on = false } }
    player.allowSound()
    await player.finished()
    for _ in 0..<20 where stage.model.timeline != nil { await Task.yield() }

    #expect(stage.model.timeline == nil)
    #expect(stage.sounds.sounding.isEmpty)
    #expect(player.sound == .muted && player.soundPlan == nil && !player.audible)
    stage.clock.advance(.seconds(10))
    #expect(micHeard(stage.gate, at: stage.clock.now))
}
