import AppKit
import Foundation
import RecallProcessTestSupport
import SwiftUI
import Testing

@testable import RecallApp
@testable import RecallAudio

@MainActor
private func measured(_ player: TimelinePlayerModel, width: CGFloat) -> CGSize {
    NSHostingController(rootView: TimelineSoundNotes(player: player))
        .sizeThatFits(in: CGSize(width: width, height: 10_000))
}

@MainActor
private func spokenPanel() async throws -> (TimelineFixture, SearchPanelModel, TickScript) {
    let fixture = try TimelineFixture()
    let tape = try fixture.recording(0, seconds: 4)
    let item = try fixture.speech(0, length: 4, segment: tape, text: "Layout words")
    let panel = SearchPanelModel()
    panel.update(
        audioState("Audio: mic recording, system recording, 0 clips saved"),
        search: nil
    )
    let script = TickScript()
    panel.showTimeline([item], player: script.player(SilentSounds()))
    let session = try #require(panel.timeline)
    await session.player.load(items: session.items, context: fixture.context) {
        panel.timeline === session
    }
    try #require(session.player.hasSpeech)
    return (fixture, panel, script)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func theSoundWarningKeepsItsButtonsOnAStandardOrNarrowPanel() async throws {
    let (fixture, panel, _) = try await spokenPanel()
    defer { fixture.clean() }
    let player = try #require(panel.timeline?.player)
    #expect(measured(player, width: 684).height < 1)

    #expect(panel.timelineKey(46))
    #expect(player.soundPlan?.warning == [micPauses, systemPauses])
    #expect(measured(player, width: 684).height < 1)
    let request = try #require(player.pendingSound)
    for width: CGFloat in [368, 300] {
        let view = SoundConfirmation(
            request: request,
            identifier: "sound",
            above: true,
            answer: player.answerSound
        )
        let size = NSHostingController(rootView: view)
            .sizeThatFits(in: CGSize(width: width, height: 10_000))
        #expect(size.width <= width + 0.5)
        #expect(size.height > 60 && size.height < 180)
    }
    player.stop()
}

@MainActor @Test(.timeLimit(.minutes(1)))
func theSoundStatusStaysWithinTwoLinesHoweverNarrowTheRowIs() async throws {
    let (fixture, panel, script) = try await spokenPanel()
    defer { fixture.clean() }
    let player = try #require(panel.timeline?.player)
    player.consentToSound()

    var sizes: [CGFloat: CGSize] = [:]
    script.onTick = { count in
        guard count == 3 else { return }
        for width: CGFloat in [684, 120, 18] { sizes[width] = measured(player, width: width) }
        player.pause()
    }
    #expect(panel.timelineKey(49))
    await player.finished()

    let full = try #require(sizes[684])
    let squeezed = try #require(sizes[18])
    #expect(full.height > 0 && full.height < 20)
    #expect(try #require(sizes[120]).height <= full.height * 2 + 2)
    #expect(squeezed.height <= full.height * 2 + 2)
    #expect(measured(player, width: 684).height < 1)
    player.stop()
}

@MainActor @Test(.timeLimit(.minutes(1)))
func theSoundStatusHoldsItsLineBetweenClipsWhilePlaybackRuns() async throws {
    let (fixture, panel, script) = try await spokenPanel()
    defer { fixture.clean() }
    let player = try #require(panel.timeline?.player)
    player.consentToSound()

    var quietButPlaying: (audible: Bool, height: CGFloat)?
    script.onTick = { count in
        guard count == 3 else { return }
        player.mute()
        player.consentToSound()
        quietButPlaying = (player.audible, measured(player, width: 684).height)
        player.pause()
    }
    #expect(panel.timelineKey(49))
    await player.finished()

    let seen = try #require(quietButPlaying)
    #expect(!seen.audible)
    #expect(seen.height > 0)
    player.stop()
}

@MainActor @Test(.timeLimit(.minutes(1)))
func theSoundWarningDoesNotReserveSpaceBetweenControlsAndTracks() async throws {
    let (fixture, panel, _) = try await spokenPanel()
    defer { fixture.clean() }
    let player = try #require(panel.timeline?.player)
    #expect(panel.timelineKey(46))
    let minimum = NSHostingController(rootView: TimelineSoundNotes(player: player))
        .sizeThatFits(in: .zero)
    #expect(minimum.height < 1)
    player.stop()
}

@MainActor @Test(.timeLimit(.minutes(10)))
func theSmallestPanelKeepsItsSizeThroughTheSoundWarningAndPlayback() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(0, seconds: 4)
    let item = try fixture.speech(0, length: 4, segment: tape, text: "Panel words")
    let panel = SearchPanelModel()
    panel.update(
        audioState("Audio: mic recording, system recording, 0 clips saved"),
        search: nil
    )
    let script = TickScript()
    panel.showTimeline([item], player: script.player(SilentSounds()))
    let session = try #require(panel.timeline)
    let player = session.player
    let size = NSSize(width: 720, height: 420)
    let window = SearchWindow(
        contentRect: NSRect(origin: .zero, size: size),
        styleMask: [.borderless, .fullSizeContentView],
        backing: .buffered,
        defer: true
    )
    window.isReleasedWhenClosed = false
    let host = NSHostingView(
        rootView: MomentTimeline(
            items: session.items,
            context: fixture.context,
            canAccess: { panel.timeline === session },
            onBack: {},
            player: player
        )
    )
    window.contentView = host
    window.setFrame(NSRect(origin: .zero, size: size), display: false)
    defer {
        player.stop()
        window.contentView = nil
        window.close()
    }
    func frame() -> NSSize {
        host.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        return window.frame.size
    }
    try await waitUntil("the timeline to load") {
        _ = frame()
        return !player.loading && player.evidence != nil
    }
    try #require(player.hasSpeech && !player.loading)
    #expect(frame() == size)

    #expect(panel.timelineKey(46))
    #expect(player.soundPlan?.warning == [micPauses, systemPauses])
    #expect(frame() == size)
    #expect(panel.timelineKey(53))
    #expect(player.sound == .muted && panel.timeline === session)
    #expect(frame() == size)

    #expect(panel.timelineKey(46))
    #expect(frame() == size)
    player.allowSound()
    #expect(player.sound == .on)
    #expect(frame() == size)

    var playing: (size: NSSize, sounding: Bool)?
    script.onTick = { count in
        guard count == 3 else { return }
        playing = (frame(), player.playing && player.audible)
        player.pause()
    }
    #expect(panel.timelineKey(49))
    await player.finished()
    #expect(playing?.size == size)
    #expect(playing?.sounding == true)
    #expect(frame() == size)
}

@MainActor @Test func soundConfirmationFitsAboveBothTimelineSizesAndBesideAScrolledMoment() {
    let clock = GateClock()
    let gate = PreviewAudioGate(clock: { clock.now })
    gate.systemLeavesOutRecall(from: clock.now)
    let capture = AudioCapture(recording: [.system], unknown: [.mic])
    let request = SoundRequest(plan: SoundPlan(capture, gate: gate))
    #expect(request.plan.warning == [systemKeeps, leaveOutLapses, micDoubtPauses])
    let narrow = CGSize(width: 300, height: 340)
    for trigger in [
        CGRect(x: 10, y: 138, width: 42, height: 42),
        CGRect(x: 248, y: 168, width: 42, height: 42),
    ] {
        let placement = SoundPlacement(trigger: trigger, size: narrow)
        #expect(placement.width == 276 && placement.x == 12)
        let room = (placement.above ? placement.y : narrow.height - placement.y) - 12
        let view = SoundConfirmation(
            request: request,
            identifier: "sound",
            above: placement.above,
            answer: { _, _ in }
        )
        let card = NSHostingController(rootView: view)
            .sizeThatFits(in: CGSize(width: placement.width, height: room))
        #expect(card.height > 60 && card.height <= room + 0.5)
        #expect(card.width <= placement.width + 0.5)
    }
    for size in [
        NSSize(width: 720, height: 420), PanelPlaces.size, TimelineWindowSize.expandedSize,
    ] {
        for center in [230.0, 278.0] {
            let trigger = CGRect(x: center - 35, y: size.height - 118, width: 70, height: 20)
            let placement = SoundPlacement(trigger: trigger, size: size)
            #expect(placement.above && placement.y < trigger.minY)
            #expect(placement.x >= 12 && placement.x + placement.width <= size.width - 12)
            let view = SoundConfirmation(
                request: request,
                identifier: "sound",
                above: true,
                answer: { _, _ in }
            )
            let card = NSHostingController(rootView: view)
                .sizeThatFits(in: CGSize(width: placement.width, height: size.height))
            #expect(card.height < placement.y && card.width <= placement.width + 0.5)
        }
        for y in [76.0, size.height - 64] {
            let trigger = CGRect(x: 42, y: y, width: 42, height: 42)
            let placement = SoundPlacement(trigger: trigger, size: size)
            #expect(placement.x == 12)
            #expect(placement.above ? placement.y < trigger.minY : placement.y > trigger.maxY)
        }
    }
}

@MainActor @Test(.timeLimit(.minutes(1)))
func soundConfirmationRoutesKeysToTheChoicesAndRequiresAnotherAnswerAfterAChange() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(0, seconds: 4)
    let item = try fixture.speech(0, length: 4, segment: tape)
    let controller = SearchPanelController()
    let panel = try #require(
        controller.prepare(
            search: fixture.panel.search,
            state: audioState("Audio: mic recording, system off, 0 clips saved")
        )
    )
    #expect(!controller.suppressRepeat(49))
    let sounds = SilentSounds()
    let script = TickScript()
    let player = script.player(sounds)
    defer { player.stop() }
    panel.showTimeline([item], player: player)
    await player.load(items: [item], context: fixture.context)
    player.seek(to: 1)
    #expect(controller.handle(46))
    try #require(player.sound == .asking)
    for code: UInt16 in [48, 49, 36, 76] {
        #expect(!controller.handle(code))
    }
    #expect(!controller.handle(48, .shift))
    #expect(controller.handle(124))
    #expect(player.offset == 1 && player.sound == .asking && !player.playing)
    #expect(controller.handle(53))
    #expect(panel.timeline?.player === player && player.sound == .muted)
    player.soundControlFocused = true
    #expect(controller.suppressRepeat(49) && controller.suppressRepeat(46))
    #expect(!controller.suppressRepeat(124))
    for key: UInt16 in [36, 49, 76] {
        #expect(controller.handle(key))
        #expect(player.sound == .asking && !player.playing)
        #expect(controller.handle(53))
        #expect(player.sound == .muted)
    }
    player.soundControlFocused = false
    #expect(controller.handle(46))
    func card() throws -> SoundConfirmation {
        SoundConfirmation(
            request: try #require(player.pendingSound),
            identifier: "sound",
            above: true,
            answer: player.answerSound
        )
    }
    let cancelled = try card()
    _ = cancelled.activate(nil)
    #expect(player.sound == .asking)
    _ = cancelled.activate(.cancel)
    #expect(player.sound == .muted && player.offset == 1)
    #expect(controller.handle(46))
    let first = try card()
    #expect(cancelled.request.id != first.request.id)
    _ = cancelled.activate(.play)
    _ = cancelled.activate(.cancel)
    #expect(player.pendingSound?.id == first.request.id)
    panel.update(
        audioState("Audio: mic recording, system recording, 0 clips saved"),
        search: fixture.panel.search
    )
    _ = first.activate(.play)
    let replacement = try card()
    #expect(replacement.request.id != first.request.id)
    #expect(replacement.request.plan.warning == [micPauses, systemPauses])
    _ = first.activate(.play)
    _ = first.activate(.cancel)
    _ = replacement.activate(.play, phase: .repeat)
    #expect(player.pendingSound?.id == replacement.request.id)
    #expect(player.offset == 1 && sounds.events.isEmpty)
    _ = replacement.activate(.play)
    #expect(player.sound == .on && !player.playing && sounds.events.isEmpty)
    #expect(controller.handle(49))
    await player.finished()
    #expect(!sounds.events.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func soundConfirmationEscapeKeepsTheSingleMomentOpen() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let item = try fixture.speech(0)
    let controller = SearchPanelController()
    let panel = try #require(
        controller.prepare(search: fixture.panel.search, state: audioState(nil))
    )
    panel.detail = item
    let player = MomentDetailModel()
    defer { player.stop() }
    panel.detailPlayer = player
    await player.load(item: item, context: fixture.context, audio: { panel.audioCapture })
    player.audioRange = 0...2
    player.askForSound()
    try #require(player.sound == .asking)
    let cancelled = try #require(player.pendingSound)
    #expect(controller.handle(53))
    #expect(panel.detail == item && player.sound == .muted && !player.playing)
    player.askForSound()
    let fresh = try #require(player.pendingSound)
    player.answerSound(cancelled, .play)
    player.answerSound(cancelled, .cancel)
    #expect(player.pendingSound?.id == fresh.id)
    #expect(controller.handle(53))
    #expect(controller.handle(53))
    #expect(panel.detail == nil)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func soundConfirmationDiscardsReplacedMomentActionsBeforeTheNextApproval() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let item = try fixture.speech(0)
    let model = MomentDetailModel(gate: PreviewAudioGate())
    defer { model.stop() }
    var capture = AudioCapture(recording: [.mic], unknown: [])
    await model.load(item: item, context: fixture.context, audio: { capture })
    model.audioRange = 0...2
    model.askForSound()
    func card() throws -> SoundConfirmation {
        SoundConfirmation(
            request: try #require(model.pendingSound),
            identifier: "sound",
            above: false,
            answer: model.answerSound
        )
    }
    let old = try card()
    #expect(old.request.plan.warning == [micPauses])
    capture = AudioCapture(recording: [.mic, .system], unknown: [])
    _ = old.activate(.play)
    let fresh = try card()
    #expect(fresh.request.plan.warning == [micPauses, systemPauses])
    _ = old.activate(.play)
    _ = old.activate(.cancel)
    _ = fresh.activate(.play, phase: .repeat)
    #expect(model.pendingSound?.id == fresh.request.id && !model.playing)
    _ = fresh.activate(.play)
    #expect(model.sound == .on && model.pendingSound == nil && !model.playing)
}

@Test func soundConfirmationClearsTheWholeMomentRowOnEitherSideWhileScrolling() {
    let size = CGSize(width: 720, height: 490)
    for scroll: CGFloat in [0, 8, 96, 188] {
        let trigger = CGRect(x: 42, y: 242 - scroll, width: 20, height: 20)
        let slider = CGRect(x: 78, y: 232.125 - scroll, width: 600, height: 20)
        let controls = CGRect(x: 42, y: slider.minY, width: 636, height: 40)
        let placement = SoundPlacement(trigger: trigger, size: size, controls: controls)
        #expect(placement.above == (controls.midY >= size.height / 2))
        let card = CGRect(
            x: placement.x,
            y: placement.above ? placement.y - 80 : placement.y,
            width: placement.width,
            height: 80
        )
        #expect(CGRect(origin: .zero, size: size).contains(card))
        #expect(card.minX <= trigger.midX && card.maxX >= trigger.midX)
        #expect(!card.intersects(slider))
        #expect(!card.intersects(controls.insetBy(dx: 0, dy: -11)))
    }
}
