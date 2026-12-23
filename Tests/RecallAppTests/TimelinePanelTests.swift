import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallProcessTestSupport
import RecallStorage
import SwiftUI
import Testing

@testable import RecallApp

private func row(_ name: String, at offset: TimeInterval) -> SearchItem {
    let moment = Moment(
        timestamp: Date(timeIntervalSince1970: 1_700_000_000 + offset),
        appName: name,
        bundleID: "test.timeline",
        windowTitle: "Plan",
        text: "Synthetic \(name)",
        source: .accessibility
    )
    return SearchItem(source: .screen(moment), snippet: name, score: 1, foundBy: [.keyword])
}

@MainActor
private final class Marks {
    var held = true
}

@MainActor
private func searched() -> (SearchPanelModel, [SearchItem]) {
    let model = SearchPanelModel()
    model.request.query = "plan"
    model.period = .week
    let rows = [row("Third", at: 30), row("Second", at: 20), row("First", at: 10)]
    model.accept(SearchResponse(items: rows, mode: .keyword), for: model.request)
    model.move(1)
    return (model, rows)
}

@MainActor @Test func timelineOpensOverTheResultsAndReturnsToTheSameSearch() {
    let (model, rows) = searched()
    let request = model.request
    let focus = model.focus

    model.showTimeline([])
    #expect(model.timeline == nil)
    model.showTimeline([rows[2], rows[0]])
    let session = model.timeline
    #expect(session?.items == [rows[2], rows[0]])
    #expect(model.detail == nil)

    #expect(model.timelineKey(125))
    #expect(model.timelineKey(126))
    #expect(model.timelineKey(36))
    #expect(model.timelineKey(76))
    #expect(model.timelineKey(0))
    #expect(!model.timelineKey(48))
    #expect(model.timeline === session)
    #expect(model.selection == 1 && model.detail == nil)

    #expect(model.timelineKey(53))
    #expect(model.timeline == nil)
    #expect(model.request == request && model.period == .week)
    #expect(model.items == rows && model.selection == 1)
    #expect(model.completed == request && !model.loading)
    #expect(model.detail == nil)
    #expect(model.focus == focus + 1)
    #expect(!model.timelineKey(53))
    model.closeTimeline()
    #expect(model.focus == focus + 1)
}

@MainActor @Test func timelineOpenedFromOneMomentReturnsToThatMoment() {
    let (model, rows) = searched()
    model.open()
    #expect(model.detail == rows[1])
    model.showTimeline([rows[1]])
    #expect(model.timeline?.items == [rows[1]])
    #expect(model.detail == rows[1])

    #expect(model.timelineKey(53))
    #expect(model.timeline == nil && model.detail == rows[1])
    model.showTimeline([rows[1]])
    model.back()
    #expect(model.timeline == nil && model.detail == nil)
    #expect(model.selection == 1 && model.request.query == "plan")
}

@MainActor @Test func timelineSessionKeepsTheCallerAccessCheckAndStopsWhenClosed() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let shot = try fixture.moment(0)
    let model = SearchPanelModel()
    let marks = Marks()
    model.showTimeline([shot], canAccess: { marks.held })
    let session = try #require(model.timeline)
    #expect(session.canAccess())
    marks.held = false
    #expect(!session.canAccess())
    marks.held = true

    await session.player.load(items: session.items, context: fixture.context) {
        model.timeline === session && session.canAccess()
    }
    #expect(session.player.canShow)
    #expect(session.player.evidence?.lines.count == 1)
    model.showTimeline([shot])
    #expect(model.timeline !== session)
    #expect(session.player.evidence == nil && !session.player.canShow)

    let replacement = try #require(model.timeline)
    await replacement.player.load(items: replacement.items, context: fixture.context) {
        model.timeline === replacement
    }
    #expect(replacement.player.canShow)
    model.closeTimeline()
    #expect(replacement.player.evidence == nil && !replacement.player.canShow)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelinePanelSessionPlaysSilentlyInsideTheSelectedScope() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(0, seconds: 8)
    let opening = try fixture.speech(0, length: 2, segment: tape, text: "Opening words")
    let between = try fixture.speech(2, length: 4, segment: tape, text: "Unselected words")
    let closing = try fixture.speech(6, length: 2, segment: tape, text: "Closing words")
    let model = SearchPanelModel()
    let rows = [closing, between, opening]
    model.request.query = "words"
    model.accept(SearchResponse(items: rows, mode: .keyword), for: model.request)
    model.move(2)
    let request = model.request
    let marks = Marks()
    let sounds = SilentSounds()
    let script = TickScript()

    model.showTimeline(
        [closing, opening],
        canAccess: { marks.held },
        player: script.player(sounds)
    )
    let session = try #require(model.timeline)
    let player = session.player
    #expect(player === script.model)
    func open() async {
        await player.load(items: session.items, context: fixture.context) {
            model.timeline === session && session.canAccess()
        }
    }
    func insideSelection() -> Bool {
        script.times.map { $0.timeIntervalSince(fixture.start) }.allSatisfy {
            (0...2).contains($0) || (6...8).contains($0)
        }
    }
    await open()
    player.consentToSound()
    #expect(player.evidence?.lines.map(\.text) == ["Opening words", "Closing words"])

    script.onTick = { count in
        if count == 2 { #expect(model.timelineKey(49)) }
    }
    #expect(model.timelineKey(49))
    #expect(player.playing)
    await player.finished()
    #expect(!player.playing && player.offset == 0.25)
    #expect(sounds.events == [.play(0, 0), .stop(0)])

    script.onTick = { count in
        if count == 4 { player.seek(to: 3) }
    }
    #expect(model.timelineKey(124))
    #expect(player.offset == 1.25)
    player.play()
    await player.finished()
    #expect(player.offset == 4 && !player.playing)
    #expect(
        sounds.events == [
            .play(0, 0), .stop(0), .play(1, 1.25), .stop(1), .play(2, 1.25), .stop(2),
        ]
    )
    #expect(insideSelection())
    #expect(Set(sounds.clips.joined()) == [1_000, 2_000, 7_000, 8_000])

    script.onTick = { count in
        if count == 9 { marks.held = false }
    }
    #expect(model.timelineKey(115))
    player.play()
    await player.finished()
    #expect(sounds.sounding.isEmpty)
    #expect(player.evidence == nil && !player.canShow && !player.playing)
    #expect(insideSelection())

    marks.held = true
    await open()
    player.consentToSound()
    script.onTick = { count in
        if count == 12 { model.closeTimeline() }
    }
    player.play()
    await player.finished()
    #expect(model.timeline == nil)
    #expect(sounds.sounding.isEmpty)
    #expect(player.evidence == nil && player.offset == 0 && !player.playing)
    #expect(insideSelection())
    #expect(!sounds.clips.joined().contains { (3_000...6_000).contains($0) })
    #expect(model.request == request && model.items == rows && model.selection == 2)
    #expect(model.detail == nil)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineTrackTakesThePointerAndScrubsOnlyOntoSelectedTime() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let first = try fixture.speech(0, length: 6)
    let second = try fixture.speech(100, length: 4)
    let player = TickScript().player(SilentSounds())
    defer { player.stop() }
    await player.load(items: [second, first], context: fixture.context)
    let selection = try #require(player.evidence?.selection)
    let layout = TimelineLayout(selection: selection, width: 526)
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 526, height: 60),
        styleMask: [.borderless],
        backing: .buffered,
        defer: true
    )
    window.isReleasedWhenClosed = false
    window.isMovableByWindowBackground = true
    let surface = TimelineScrubSurface.Surface(frame: NSRect(x: 0, y: 0, width: 526, height: 60))
    surface.scrub = { player.seek(to: layout.offset(x: $0)) }
    window.contentView = surface
    func pointer(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type,
                location: NSPoint(x: x, y: 20),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
    }
    func seconds() -> TimeInterval? {
        player.place.map { $0.time.timeIntervalSince(fixture.start) }
    }

    #expect(!surface.mouseDownCanMoveWindow)
    #expect(surface.acceptsFirstMouse(for: nil))
    surface.mouseDown(with: try pointer(.leftMouseDown, 150))
    #expect(player.offset == 3 && seconds() == 3)
    surface.mouseDragged(with: try pointer(.leftMouseDragged, 312))
    #expect(player.offset == 6 && seconds() == 100)
    surface.mouseDragged(with: try pointer(.leftMouseDragged, 426))
    #expect(player.offset == 8 && seconds() == 102)
    surface.mouseDragged(with: try pointer(.leftMouseDragged, 4_000))
    #expect(player.offset == 10 && seconds() == 104)
    surface.mouseDragged(with: try pointer(.leftMouseDragged, -900))
    #expect(player.offset == 0 && seconds() == 0)
}

@MainActor @Test func timelinePanelDismissalStopsAnOpenTimeline() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let shot = try fixture.moment(0)
    let panel = SearchPanelController()
    let model = try #require(panel.prepare(search: nil, state: MenuState()))
    model.showTimeline([shot], player: TickScript().player(SilentSounds()))
    let session = try #require(model.timeline)
    await session.player.load(items: session.items, context: fixture.context) {
        model.timeline === session
    }
    #expect(session.player.canShow)

    panel.dismiss()
    #expect(panel.model == nil && model.timeline == nil)
    #expect(session.player.evidence == nil && !session.player.canShow)
}

@MainActor @Test func timelineWindowGrowsInsideTheScreenAndKeepsItsCentre() {
    let visible = NSRect(x: 0, y: 0, width: 1_600, height: 1_000)
    let compact = NSRect(x: 440, y: 300, width: 720, height: 490)
    let grown = TimelineWindowSize.frame(
        TimelineWindowSize.expandedSize,
        around: compact,
        within: visible
    )
    #expect(grown.size == TimelineWindowSize.expandedSize)
    #expect(grown.midX == compact.midX && grown.midY == compact.midY)

    let corner = NSRect(x: 900, y: 600, width: 720, height: 490)
    let held = TimelineWindowSize.frame(
        TimelineWindowSize.expandedSize,
        around: corner,
        within: visible
    )
    #expect(visible.insetBy(dx: 10, dy: 10).contains(held))

    let small = NSRect(x: 0, y: 0, width: 900, height: 600)
    let fitted = TimelineWindowSize.frame(
        TimelineWindowSize.expandedSize,
        around: compact,
        within: small
    )
    #expect(fitted == NSRect(x: 10, y: 10, width: 880, height: 580))
}

@MainActor @Test func growingAndShrinkingAgainNeverChangesTheCompactSize() {
    let visible = NSRect(x: 0, y: 71, width: 1_280, height: 699)
    var window = NSRect(x: 280, y: 213, width: 720, height: 490)
    for _ in 0..<10 {
        let grown = TimelineWindowSize.frame(
            TimelineWindowSize.expandedSize,
            around: window,
            within: visible
        )
        #expect(grown.size == NSSize(width: 1_180, height: 679))
        window = TimelineWindowSize.frame(window.size, around: grown, within: visible)
        #expect(window.size == NSSize(width: 720, height: 490))
    }
}

@MainActor @Test func timelineWindowReturnsToItsCompactSize() {
    let visible = NSRect(x: 0, y: 0, width: 1_600, height: 1_000)
    let window = NSWindow(
        contentRect: NSRect(x: 440, y: 300, width: 720, height: 490),
        styleMask: [.borderless],
        backing: .buffered,
        defer: true
    )
    window.isReleasedWhenClosed = false
    let anchor = TimelineWindowSize.Anchor()
    anchor.visible = { _ in visible }
    anchor.expanded = true
    #expect(window.frame.size == NSSize(width: 720, height: 490))
    window.contentView?.addSubview(anchor)
    #expect(window.frame.size == TimelineWindowSize.expandedSize)
    #expect(!window.isVisible)

    window.setFrameOrigin(NSPoint(x: 300, y: 100))
    let moved = window.frame
    anchor.expanded = false
    #expect(window.frame.size == NSSize(width: 720, height: 490))
    #expect(window.frame.midX == moved.midX && window.frame.midY == moved.midY)
    anchor.expanded = false
    #expect(window.frame.size == NSSize(width: 720, height: 490))
    #expect(!window.isVisible)
}

@MainActor
@Test(
    .enabled(if: ProcessInfo.processInfo.environment["RECALL_TIMELINE_PICTURE"] != nil),
    .timeLimit(.minutes(10))
)
func timelineViewDrawsOffscreenFromSyntheticMoments() async throws {
    let folder = try #require(ProcessInfo.processInfo.environment["RECALL_TIMELINE_PICTURE"])
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let shot = try fixture.moment(20, updated: 23, app: "Slides", text: "Launch plan\nQ3 budget")
    try await fixture.movie(20.5, first: 0xFF20_60C0, second: 0xFFC0_8020)
    let mic = try fixture.recording(22, seconds: 6)
    let system = try fixture.recording(22, seconds: 6, stream: .system)
    let said = try fixture.speech(22, length: 3, segment: mic, text: "We ship the draft first.")
    let heard = try fixture.speech(
        24,
        length: 3,
        stream: .system,
        segment: system,
        text: "Agreed, then the sync work."
    )
    let later = try fixture.speech(90, length: 4, text: "This line has no saved audio.")
    let changed = try fixture.speech(200, text: "Changed after the search")
    guard case .audio(var record) = changed.source else {
        Issue.record("Expected a transcript")
        return
    }
    record.speaker = "Speaker 2"
    try fixture.context.database.transcripts.updateSpeakers(of: [record])
    let items = [changed, later, heard, said, shot]

    for (name, size, expanded) in [
        ("compact", NSSize(width: 720, height: 490), false),
        ("expanded", TimelineWindowSize.expandedSize, true),
    ] {
        let player = TickScript().player(SilentSounds())
        defer { player.stop() }
        player.expanded = expanded
        let host = NSHostingView(
            rootView: MomentTimeline(
                items: items,
                context: fixture.context,
                canAccess: { true },
                onBack: {},
                player: player
            )
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
        )
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        try await waitUntil("the timeline to load") {
            await player.settled()
            return player.evidence != nil && player.image != nil
        }
        player.seek(to: 3.5)
        await player.settled()
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))

        #expect(player.evidence?.lines.count == 4)
        #expect(player.evidence?.unavailable.map(\.reason) == [.changed])
        var colors = Set<UInt32>()
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 8) {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 8) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                    continue
                }
                let red = UInt32(color.redComponent * 15)
                let green = UInt32(color.greenComponent * 15)
                let blue = UInt32(color.blueComponent * 15)
                colors.insert(red << 8 | green << 4 | blue)
            }
        }
        #expect(colors.count > 12)
    }
}
