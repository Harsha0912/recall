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
    let wide = measured(player, width: 684)
    let narrow = measured(player, width: 300)

    #expect(wide.width <= 684.5 && wide.height > 0 && wide.height < 80)
    #expect(narrow.width <= 300.5)
    #expect(narrow.height > wide.height && narrow.height < 220)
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
func theSoundWarningAsksForNoMinimumHeightAtAZeroProposal() async throws {
    let (fixture, panel, _) = try await spokenPanel()
    defer { fixture.clean() }
    let player = try #require(panel.timeline?.player)
    #expect(panel.timelineKey(46))
    let minimum = NSHostingController(rootView: TimelineSoundNotes(player: player))
        .sizeThatFits(in: .zero)
    #expect(minimum.height < 120)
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
