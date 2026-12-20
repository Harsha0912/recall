import AppKit
import Foundation
import SwiftUI
import Testing

@testable import RecallApp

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
    let lines = try #require(player.soundPlan?.warning)
    for width: CGFloat in [368, 300] {
        let view = SoundConfirmation(
            lines: lines,
            identifier: "sound",
            above: true,
            cancel: player.cancelSound,
            allow: player.allowSound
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

@MainActor @Test(.timeLimit(.minutes(1)))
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
    for _ in 0..<100 where player.loading || player.evidence == nil {
        try await Task.sleep(for: .milliseconds(20))
        _ = frame()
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
    for size in [
        NSSize(width: 720, height: 420), PanelPlaces.size, TimelineWindowSize.expandedSize,
    ] {
        for center in [230.0, 278.0] {
            let trigger = CGRect(x: center - 35, y: size.height - 118, width: 70, height: 20)
            let placement = SoundPlacement(trigger: trigger, size: size)
            #expect(placement.above && placement.y < trigger.minY)
            #expect(placement.x >= 12 && placement.x + placement.width <= size.width - 12)
            let view = SoundConfirmation(
                lines: [micDoubtPauses, systemKeeps, leaveOutLapses],
                identifier: "sound",
                above: true,
                cancel: {},
                allow: {}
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
    #expect(controller.handle(46))
    func card() throws -> SoundConfirmation {
        SoundConfirmation(
            lines: try #require(player.soundPlan?.warning),
            identifier: "sound",
            above: true,
            cancel: player.cancelSound,
            allow: player.allowSound
        )
    }
    _ = try card().activate(nil)
    #expect(player.sound == .asking)
    _ = try card().activate(.cancel)
    #expect(player.sound == .muted && player.offset == 1)
    #expect(controller.handle(46))
    panel.update(
        audioState("Audio: mic recording, system recording, 0 clips saved"),
        search: fixture.panel.search
    )
    _ = try card().activate(.play)
    #expect(player.sound == .asking && player.soundPlan?.warning == [micPauses, systemPauses])
    #expect(player.offset == 1 && sounds.events.isEmpty)
    _ = try card().activate(.play)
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
    await player.load(item: item, context: fixture.context)
    player.audioRange = 0...2
    player.askForSound()
    try #require(player.sound == .asking)
    #expect(controller.handle(53))
    #expect(panel.detail == item && player.sound == .muted && !player.playing)
    #expect(controller.handle(53))
    #expect(panel.detail == nil)
}
