import Foundation
import RecallCore
import RecallKit
import Testing
import os

@testable import RecallApp
@testable import RecallAudio

let micPauses = "Microphone recording pauses while sound plays."
let systemPauses = "System audio recording pauses while sound plays."
let systemKeeps = "System audio keeps recording without Recall's own sound."
let leaveOutLapses = "If Recall's sound can no longer be left out, playback stops and asks again."
let systemDoubtPauses =
    "System audio status is unknown. If it is recording, it pauses while sound plays."
let micDoubtPauses =
    "Microphone status is unknown. If it is recording, it pauses while sound plays."

final class GateClock: Sendable {
    private let instant = OSAllocatedUnfairLock(initialState: ContinuousClock.now)

    var now: ContinuousClock.Instant { instant.withLock { $0 } }

    func advance(_ duration: Duration) { instant.withLock { $0 += duration } }
}

func audioState(
    _ line: String?,
    _ control: RecordingState = RecordingState()
) -> MenuState {
    var state = MenuState()
    state.isDatabaseOpen = true
    state.control = control
    state.sourceLines = line.map { [$0] } ?? []
    return state
}

func micHeard(_ gate: PreviewAudioGate, at instant: ContinuousClock.Instant) -> Bool {
    let piece = AudioSamples(
        samples: [Float](repeating: 0, count: 1_600),
        startedAt: Date(),
        heardAt: instant
    )
    return gate.excludedParts(of: piece, in: .mic) == nil
}

@MainActor
private struct Stage {
    let fixture: TimelineFixture
    let panel: SearchPanelModel
    let sounds: SilentSounds
    let script: TickScript
    let clock: GateClock
    let gate: PreviewAudioGate
    let items: [SearchItem]
    let player: TimelinePlayerModel

    init(overlapping: Bool = false) async throws {
        let fixture = try TimelineFixture()
        let mic = try fixture.recording(0, seconds: 4)
        var items = [try fixture.speech(0, length: 4, segment: mic, text: "Near words")]
        if overlapping {
            let system = try fixture.recording(0, seconds: 4, stream: .system)
            items.append(
                try fixture.speech(
                    1,
                    length: 2,
                    stream: .system,
                    segment: system,
                    text: "Far words"
                )
            )
        }
        let panel = SearchPanelModel()
        let sounds = SilentSounds()
        let script = TickScript()
        let clock = GateClock()
        let gate = PreviewAudioGate(clock: { clock.now })
        let player = TimelinePlayerModel(makeSound: sounds.make, gate: gate, tick: script.tick)
        script.model = player
        panel.showTimeline(items, player: player)
        let session = try #require(panel.timeline)
        await player.load(items: session.items, context: fixture.context) {
            panel.timeline === session
        }
        try #require(player.hasSpeech)
        self.fixture = fixture
        self.items = items
        self.panel = panel
        self.sounds = sounds
        self.script = script
        self.clock = clock
        self.gate = gate
        self.player = player
    }

    func status(_ line: String?, _ control: RecordingState = RecordingState()) {
        panel.update(audioState(line, control), search: nil)
    }

    func ask() -> [String]? {
        player.cancelSound()
        #expect(panel.timelineKey(46))
        #expect(player.sound == .asking)
        return player.soundPlan?.warning
    }
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineNamesEachStreamFromLiveStatusBeforeAnySound() async throws {
    let stage = try await Stage()
    defer { stage.fixture.clean() }

    stage.status("Audio: mic recording, system recording, 2 clips saved")
    #expect(stage.ask() == [micPauses, systemPauses])
    stage.status("Audio: mic recording, system off, 0 clips saved")
    #expect(stage.ask() == [micPauses])
    stage.status(nil)
    #expect(stage.ask() == [micDoubtPauses, systemDoubtPauses])
    stage.status("Audio: mic recording, system waiting to retry (no display), 0 clips saved")
    #expect(stage.ask() == [micPauses, systemDoubtPauses])
    stage.status(
        "Audio: mic off, system needs Screen Recording permission, 0 clips saved",
        RecordingState(paused: true)
    )
    #expect(stage.ask() == ["Recall is not recording audio right now."])
    stage.status("Audio: mic off, system off, 0 clips saved")
    #expect(stage.ask() == [micDoubtPauses])
    stage.status("Audio: mic recording, system off, 0 clips saved", RecordingState(callMode: true))
    #expect(stage.ask() == [micPauses, systemDoubtPauses])

    stage.status("Audio: mic recording, system recording (silenced: one app), 1 clip saved")
    stage.gate.systemLeavesOutRecall(from: stage.clock.now + .seconds(2))
    #expect(stage.ask() == [micPauses, systemPauses])
    stage.clock.advance(.seconds(2))
    #expect(stage.ask() == [micPauses, systemKeeps, leaveOutLapses])
    stage.status("Audio: mic saving nothing (no speech), system failed, 1 clip saved")
    #expect(stage.ask() == [micDoubtPauses, "System audio status is unknown."])

    #expect(stage.sounds.clips.isEmpty && stage.sounds.events.isEmpty)
    #expect(!stage.player.playing && !stage.player.audible)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineNeverApprovesAPlanTheUserDidNotSee() async throws {
    let stage = try await Stage()
    defer { stage.fixture.clean() }
    let player = stage.player

    stage.status("Audio: mic recording, system off, 0 clips saved")
    #expect(stage.ask() == [micPauses])
    stage.status("Audio: mic recording, system recording, 0 clips saved")
    player.allowSound()
    #expect(player.sound == .asking)
    #expect(player.soundPlan?.warning == [micPauses, systemPauses])

    player.allowSound()
    #expect(player.sound == .on)
    stage.gate.systemLeavesOutRecall(from: stage.clock.now)
    #expect(stage.panel.timelineKey(49))
    await player.finished()
    #expect(!player.playing)
    #expect(player.sound == .asking)
    #expect(player.soundPlan?.warning == [micPauses, systemKeeps, leaveOutLapses])
    #expect(stage.sounds.events.isEmpty)
    #expect(micHeard(stage.gate, at: stage.clock.now))
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineStopsSoundAndAsksAgainWhenRecordingChangesMidPlay() async throws {
    let stage = try await Stage()
    defer { stage.fixture.clean() }
    let player = stage.player
    stage.status("Audio: mic recording, system off, 0 clips saved")
    player.consentToSound()
    #expect(player.sound == .on)

    var heardDuringSound: Bool?
    var statusDuringSound: [String]?
    stage.script.onTick = { count in
        guard count == 3 else { return }
        heardDuringSound = micHeard(stage.gate, at: stage.clock.now)
        statusDuringSound = player.soundPlan?.status
        stage.status("Audio: mic recording, system recording, 0 clips saved")
    }
    #expect(stage.panel.timelineKey(49))
    await player.finished()

    #expect(heardDuringSound == false)
    #expect(statusDuringSound == ["Microphone paused while Recall plays sound"])
    #expect(stage.sounds.events == [.play(0, 0), .stop(0)])
    #expect(!player.playing && !player.audible)
    #expect(player.sound == .asking)
    #expect(player.soundPlan?.warning == [micPauses, systemPauses])
    stage.clock.advance(.seconds(10))
    #expect(micHeard(stage.gate, at: stage.clock.now))
}

@MainActor @Test(.timeLimit(.minutes(1)))
func overlappingSpeechHoldsTheGateUntilTheTimelineCloses() async throws {
    let stage = try await Stage(overlapping: true)
    defer { stage.fixture.clean() }
    let player = stage.player
    stage.status("Audio: mic recording, system recording, 0 clips saved")
    player.consentToSound()

    var together: Set<Int>?
    var heardDuringSound: Bool?
    stage.script.onTick = { count in
        guard count == 6 else { return }
        together = stage.sounds.sounding
        heardDuringSound = micHeard(stage.gate, at: stage.clock.now)
        _ = stage.panel.timelineKey(53)
    }
    #expect(stage.panel.timelineKey(49))
    await player.finished()

    #expect(together?.count == 2)
    #expect(heardDuringSound == false)
    #expect(stage.panel.timeline == nil)
    #expect(stage.sounds.sounding.isEmpty)
    #expect(player.sound == .muted && player.soundPlan == nil && !player.audible)
    stage.clock.advance(.seconds(10))
    #expect(micHeard(stage.gate, at: stage.clock.now))
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aClipThatFailsToPlayStaysSilentWithoutHoldingTheGate() async throws {
    let stage = try await Stage()
    defer { stage.fixture.clean() }
    let player = stage.player
    stage.status("Audio: mic recording, system off, 0 clips saved")
    player.consentToSound()
    stage.sounds.refusesToPlay = true

    #expect(stage.panel.timelineKey(49))
    await player.finished()

    #expect(stage.sounds.events.isEmpty)
    #expect(player.silent == Set(try stage.items.map(timelineSource)))
    #expect(player.sound == .on && !player.audible)
    #expect(micHeard(stage.gate, at: stage.clock.now))
}

@MainActor @Test(.timeLimit(.minutes(1)))
func detailAsksBeforeTheFirstSoundAndForgetsConsentWithTheMoment() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(0, seconds: 4)
    let item = try fixture.speech(0, length: 4, segment: tape, text: "Detail words")
    var status = AudioCapture(line: "Audio: mic recording, system off, 0 clips saved")
    let model = MomentDetailModel(gate: PreviewAudioGate())
    await model.load(item: item, context: fixture.context, audio: { status })
    try #require(model.audioRange != nil)

    model.togglePlayback()
    #expect(!model.playing)
    #expect(model.sound == .asking)
    #expect(model.soundPlan?.warning == [micPauses])

    status = AudioCapture(line: "Audio: mic recording, system recording, 0 clips saved")
    model.answerSound(try #require(model.pendingSound), .play)
    #expect(!model.playing)
    #expect(model.sound == .asking)
    #expect(model.soundPlan?.warning == [micPauses, systemPauses])

    model.cancelSound()
    #expect(model.sound == .muted && model.soundPlan == nil)
    model.togglePlayback()
    #expect(model.sound == .asking && !model.playing)

    await model.load(item: item, context: fixture.context, audio: { status })
    #expect(model.sound == .muted && model.soundPlan == nil && !model.playing)
    model.stop()
}

extension AudioCapture {
    fileprivate init(line: String) {
        self.init(audioState(line))
    }
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aLeaveOutChangeOnASilentStreamNeitherBlocksNorStopsSound() async throws {
    let stage = try await Stage()
    defer { stage.fixture.clean() }
    let player = stage.player
    stage.status("Audio: mic recording, system off, 0 clips saved")
    stage.gate.systemLeavesOutRecall(from: stage.clock.now)
    #expect(stage.ask() == [micPauses])
    stage.gate.systemLeavesOutRecall(from: nil)
    player.allowSound()
    #expect(player.sound == .on)

    var stillAudible: Bool?
    stage.script.onTick = { count in
        if count == 2 { stage.gate.systemLeavesOutRecall(from: stage.clock.now) }
        if count == 4 { stage.gate.systemLeavesOutRecall(from: nil) }
        if count == 6 { stillAudible = player.audible }
    }
    #expect(stage.panel.timelineKey(49))
    await player.finished()

    #expect(stillAudible == true)
    #expect(stage.sounds.events == [.play(0, 0), .stop(0)])
    #expect(player.sound == .on)
    #expect(player.offset == player.evidence?.selection.length)
}
