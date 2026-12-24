import AppKit
import RecallKit
import RecallStorage
import SwiftUI
import Testing

@testable import RecallApp

private func near(_ value: TimeInterval, _ target: TimeInterval) -> Bool {
    abs(value - target) < 0.000_001
}

@MainActor
private struct ZoomHost: View {
    let player: TimelinePlayerModel

    var body: some View {
        if let evidence = player.evidence {
            MomentTimelineTracks(
                evidence: evidence,
                offset: player.offset,
                silent: player.silent,
                seek: player.seek(to:),
                step: player.step(by:)
            )
        }
    }
}

@MainActor
private final class ZoomStage {
    static let trackWidth: CGFloat = 526

    let player: TimelinePlayerModel
    let ticks: TickScript
    let sounds = SilentSounds()
    let window: NSWindow
    let host: NSHostingView<ZoomHost>

    init(
        _ fixture: TimelineFixture,
        _ items: [SearchItem],
        tick: TimelinePlayerModel.Tick? = nil
    ) async throws {
        ticks = TickScript()
        if let tick {
            player = TimelinePlayerModel(makeSound: sounds.make, tick: tick)
        } else {
            player = ticks.player(sounds)
        }
        await player.load(items: items, context: fixture.context)
        let size = NSSize(width: Self.trackWidth + 106, height: 80)
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: ZoomHost(player: player))
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        try await settle()
    }

    var surface: TimelineZoomSurface.Surface? {
        func find(_ view: NSView) -> TimelineZoomSurface.Surface? {
            if let surface = view as? TimelineZoomSurface.Surface { return surface }
            for child in view.subviews {
                if let found = find(child) { return found }
            }
            return nil
        }
        return find(host)
    }

    var length: TimeInterval { player.evidence?.selection.length ?? 0 }

    func settle() async throws {
        for _ in 0..<4 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        host.layoutSubtreeIfNeeded()
    }

    func resize(width: CGFloat) async throws {
        let size = NSSize(width: width + 106, height: 80)
        window.setContentSize(size)
        host.frame = NSRect(origin: .zero, size: size)
        try await settle()
    }

    func pointer(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
        let surface = try #require(surface)
        let point = surface.convert(NSPoint(x: x, y: surface.bounds.midY), to: nil)
        return try #require(
            NSEvent.mouseEvent(
                with: type,
                location: point,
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

    @discardableResult
    func click(_ x: CGFloat) throws -> TimeInterval {
        let surface = try #require(surface)
        surface.mouseDown(with: try pointer(.leftMouseDown, x))
        surface.mouseUp(with: try pointer(.leftMouseUp, x))
        return player.offset
    }

    func drag(_ x: CGFloat) throws {
        try #require(surface).mouseDragged(with: try pointer(.leftMouseDragged, x))
    }

    func key(
        _ code: UInt16,
        _ text: String,
        _ flags: NSEvent.ModifierFlags = [],
        settled: Bool = false
    ) async throws -> Bool {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: text,
                charactersIgnoringModifiers: text,
                isARepeat: false,
                keyCode: code
            )
        )
        if !settled { try await settle() }
        let handled = try #require(surface).key(event)
        try await settle()
        return handled
    }

    func scroll(dx: Int32 = 0, dy: Int32 = 0, command: Bool = false, at x: CGFloat = 263)
        async throws
    {
        try await settle()
        let surface = try #require(surface)
        surface.scrollWheel(with: try wheel(dx: dx, dy: dy, command: command, at: x))
        try await settle()
    }

    func burst(dx: Int32, count: Int) throws {
        let surface = try #require(surface)
        for _ in 0..<count {
            surface.scrollWheel(with: try wheel(dx: dx, dy: 0, command: false, at: 263))
        }
    }

    func wheel(dx: Int32, dy: Int32, command: Bool, at x: CGFloat) throws -> NSEvent {
        let surface = try #require(surface)
        let made = try #require(
            CGEvent(
                scrollWheelEvent2Source: CGEventSource(stateID: .privateState),
                units: .pixel,
                wheelCount: 2,
                wheel1: dy,
                wheel2: dx,
                wheel3: 0
            )
        )
        made.flags = command ? .maskCommand : []
        made.location = CGPoint(x: surface.convert(NSPoint(x: x, y: 0), to: nil).x, y: 0)
        let event = try #require(NSEvent(cgEvent: made))
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        try #require(flags == (command ? [.command] : []))
        return event
    }

    func close() {
        player.stop()
        window.contentView = nil
        window.close()
    }
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineZoomKeepsTheDefaultScrubAndExactEdges() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let stage = try await ZoomStage(
        fixture,
        [try fixture.speech(100, length: 4), try fixture.speech(0, length: 6)]
    )
    defer { stage.close() }
    let surface = try #require(stage.surface)

    #expect(stage.length == 10)
    #expect(surface.bounds.width == ZoomStage.trackWidth)
    #expect(!surface.mouseDownCanMoveWindow && surface.acceptsFirstMouse(for: nil))
    #expect(try stage.click(150) == 3)
    surface.mouseDown(with: try stage.pointer(.leftMouseDown, 150))
    try stage.drag(426)
    #expect(stage.player.offset == 8)
    try stage.drag(-300)
    #expect(stage.player.offset == 0)
    try stage.drag(4_000)
    #expect(stage.player.offset == 10)
    surface.mouseUp(with: try stage.pointer(.leftMouseUp, 4_000))

    let down = try stage.pointer(.leftMouseDown, 280)
    let point = down.locationInWindow
    let hit = stage.host.hitTest(stage.host.superview?.convert(point, from: nil) ?? point)
    try #require(hit === surface)
    surface.mouseDown(with: down)
    try stage.drag(327)
    #expect(stage.player.place?.stretch == 1)
    surface.mouseUp(with: try stage.pointer(.leftMouseUp, 299))
    #expect(near(stage.player.offset, 5.98) && stage.player.place?.stretch == 0)

    surface.mouseDown(with: down)
    stage.player.step(by: 1)
    surface.mouseUp(with: try stage.pointer(.leftMouseUp, 280))
    #expect(near(stage.player.offset, 6.6))

    surface.mouseDown(with: down)
    surface.mouseUp(with: try stage.pointer(.leftMouseUp, -10))
    #expect(stage.player.offset == 0)

    try await stage.scroll(dx: -80, dy: -40)
    #expect(try stage.click(0) == 0)
    #expect(try stage.click(150) == 3)
    #expect(try stage.click(ZoomStage.trackWidth) == 10)
    #expect(!stage.player.playing && stage.ticks.count == 0 && stage.sounds.events.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineZoomButtonsTakeEdgeClicksAndLeaveRoomToCancel() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let stage = try await ZoomStage(fixture, [try fixture.speech(0, length: 8)])
    let window = stage.window
    defer {
        window.orderOut(nil)
        stage.close()
    }
    window.alphaValue = 0
    window.isRestorable = false
    window.hasShadow = false
    window.isExcludedFromWindowsMenu = true
    window.collectionBehavior = [.stationary, .ignoresCycle, .transient]
    window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
    try #require(window.screen == nil && !window.canBecomeKey)
    window.orderBack(nil)
    try #require(window.isVisible && window.screen == nil && !window.isKeyWindow)

    for width: CGFloat in [478, 578] {
        try await stage.resize(width: width)
        let surface = try #require(stage.surface)
        let track = surface.convert(surface.bounds, to: nil)
        try #require(track.size == NSSize(width: width, height: 69) && window.screen == nil)
        func press(_ x: CGFloat, _ y: CGFloat, zoomed: Bool = false, away: Bool = false)
            async throws -> TimeInterval
        {
            let fitted = surface.zoomed
            if fitted { _ = try await stage.key(29, "0") }
            if zoomed { _ = try await stage.key(24, "=", settled: fitted) }
            try #require(surface.zoomed == zoomed)
            var point = NSPoint(x: x, y: track.maxY - y)
            func send(_ type: NSEvent.EventType) throws {
                let event = try #require(
                    NSEvent.mouseEvent(
                        with: type,
                        location: point,
                        modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber,
                        context: nil,
                        eventNumber: 1,
                        clickCount: 1,
                        pressure: type == .leftMouseUp ? 0 : 1
                    )
                )
                window.sendEvent(event)
            }
            try send(.leftMouseDown)
            if away {
                point.y -= 34
                try send(.leftMouseDragged)
            }
            try send(.leftMouseUp)
            try await stage.settle()
            #expect(stage.player.offset == 0)
            return try stage.click(width) - stage.click(0)
        }

        #expect(near(try await press(7, 6), 8), "Zoom out is disabled at full width")
        #expect(near(try await press(19.5, 9), 8), "Gap between minus and plus")
        #expect(near(try await press(31, 6), 4), "Just past the old plus button")
        #expect(near(try await press(40.5, 9, zoomed: true), 4), "Gap between plus and Fit")
        #expect(near(try await press(30, 9, away: true), 8), "Drag away from plus")
        #expect(near(try await press(43, 1, zoomed: true), 8), "Upper left corner of Fit")
        #expect(near(try await press(38, 1), 4), "Upper right corner of plus")
        #expect(near(try await press(17, 17, zoomed: true), 8), "Lower right corner of minus")
        #expect(near(try await press(23, 6), 4), "Original plus center")
        #expect(near(try await press(46.75, 6, zoomed: true), 8), "Original Fit center")
        #expect(!window.isKeyWindow && !stage.player.playing && stage.sounds.events.isEmpty)
    }
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineZoomKeysAnchorThePlayheadAndRefineTheScrub() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let stage = try await ZoomStage(
        fixture,
        [try fixture.speech(0, length: 6), try fixture.speech(100, length: 4)]
    )
    defer { stage.close() }

    #expect(try stage.click(150) == 3)
    #expect(try await stage.key(24, "="))
    #expect(abs(try stage.click(150) - 3) < 0.01)
    let fine = try stage.click(250) - stage.click(150)
    #expect(fine > 0.9 && fine < 1.05)

    #expect(try await stage.key(24, "+", .shift))
    let finer = try stage.click(250) - stage.click(150)
    #expect(finer > 0.4 && finer < fine * 0.6)

    #expect(try await stage.key(27, "-"))
    #expect(abs(try stage.click(250) - stage.click(150) - fine) < 0.01)

    #expect(try await stage.key(29, "0"))
    #expect(try stage.click(150) == 3)
    #expect(try stage.click(250) == 5)

    #expect(!(try await stage.key(24, "=", .command)))
    #expect(!(try await stage.key(0, "a")))
    #expect(try stage.click(250) == 5)
    #expect(!stage.player.playing && stage.ticks.count == 0 && stage.sounds.events.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineZoomScrollPansOnlyWhenZoomedAndCommandScrollZooms() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let stage = try await ZoomStage(fixture, [try fixture.speech(0, length: 60)])
    defer { stage.close() }
    let width = ZoomStage.trackWidth

    try await stage.scroll(dx: -200)
    #expect(try stage.click(0) == 0)
    #expect(near(try stage.click(width), 60))

    try await stage.scroll(dy: 120, command: true)
    let shown = try stage.click(width) - stage.click(0)
    #expect(shown < 60 && shown > 1)

    try await stage.scroll(dx: -100)
    let start = try stage.click(0)
    #expect(start > 0)
    try await stage.scroll(dy: -60)
    #expect(try stage.click(0) > start)

    try await stage.scroll(dx: 100_000)
    #expect(try stage.click(0) == 0)
    try await stage.scroll(dx: -100_000)
    #expect(near(try stage.click(width), 60))
    #expect(abs(try stage.click(width) - stage.click(0) - shown) < 0.01)
    #expect(!stage.player.playing && stage.ticks.count == 0 && stage.sounds.events.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineZoomKeepsThePanWhenAClickAndScrollsArriveTogether() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let stage = try await ZoomStage(fixture, [try fixture.speech(0, length: 60)])
    defer { stage.close() }
    let width = ZoomStage.trackWidth

    try await stage.scroll(dy: 120, command: true)
    let span = try stage.click(width) - stage.click(0)
    try await stage.settle()
    #expect(span < 60 && span > 1)
    let shift = 300 * span / width
    for round in 0..<6 {
        let forward = round.isMultiple(of: 2)
        let before = try stage.click(0)
        try await stage.settle()
        let clicked = try stage.click(width / 2)
        #expect(clicked > before)
        try stage.burst(dx: forward ? -20 : 20, count: 15)
        try await stage.settle()
        let left = try stage.click(0)
        try await stage.settle()
        #expect(abs(left - before - (forward ? shift : -shift)) < 0.01)
    }
    #expect(!stage.player.playing && stage.ticks.count == 0 && stage.sounds.events.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineZoomDragPastAnEdgeAutoscrollsToTheExactEnd() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let stage = try await ZoomStage(fixture, [try fixture.speech(0, length: 40)])
    defer { stage.close() }
    let surface = try #require(stage.surface)
    let width = ZoomStage.trackWidth

    #expect(try stage.click(0) == 0)
    #expect(try await stage.key(24, "="))
    #expect(try await stage.key(24, "="))
    #expect(abs(try stage.click(width) - 10) < 0.05)

    surface.mouseDown(with: try stage.pointer(.leftMouseDown, width - 10))
    try stage.drag(width + 120)
    surface.mouseUp(with: try stage.pointer(.leftMouseUp, width / 2))
    #expect(near(stage.player.offset, 5) && surface.edge == 0)

    surface.mouseDown(with: try stage.pointer(.leftMouseDown, width - 10))
    try stage.drag(width + 120)
    #expect(abs(stage.player.offset - 10) < 0.05)
    for _ in 0..<200 where stage.player.offset < 40 - 0.000_001 {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(near(stage.player.offset, 40))
    try stage.drag(width / 2)
    let middle = stage.player.offset
    #expect(middle > 30 && middle < 40)
    try stage.drag(-120)
    try await Task.sleep(for: .milliseconds(120))
    let leaving = stage.player.offset
    #expect(leaving < middle)
    surface.mouseUp(with: try stage.pointer(.leftMouseUp, -120))
    let released = stage.player.offset
    try await Task.sleep(for: .milliseconds(150))
    #expect(stage.player.offset == released)

    surface.mouseDown(with: try stage.pointer(.leftMouseDown, 10))
    try stage.drag(-200)
    for _ in 0..<200 where stage.player.offset > 0 {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(stage.player.offset == 0)
    surface.mouseUp(with: try stage.pointer(.leftMouseUp, -200))
    #expect(try stage.click(0) == 0)
    #expect(!stage.player.playing && stage.ticks.count == 0 && stage.sounds.events.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineZoomEdgeDragDuringPlaybackScrollsWithoutJumping() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let stage = try await ZoomStage(fixture, [try fixture.speech(0, length: 40)]) {
        try await Task.sleep(for: .milliseconds(50))
        return 0.05
    }
    defer { stage.close() }
    let surface = try #require(stage.surface)
    let width = ZoomStage.trackWidth

    #expect(try stage.click(0) == 0)
    #expect(try await stage.key(24, "="))
    #expect(try await stage.key(24, "="))
    #expect(abs(try stage.click(width) - 10) < 0.05)
    surface.mouseDown(with: try stage.pointer(.leftMouseDown, width - 1))
    try stage.drag(width + 1)
    stage.player.play()
    #expect(stage.player.playing)
    var highest = stage.player.offset
    for _ in 0..<20 {
        try await Task.sleep(for: .milliseconds(25))
        highest = max(highest, stage.player.offset)
    }
    #expect(highest < 12)
    surface.mouseUp(with: try stage.pointer(.leftMouseUp, width + 1))
    try await Task.sleep(for: .milliseconds(150))
    stage.player.pause()
    try await stage.settle()
    let stopped = stage.player.offset
    #expect(try stage.click(0) <= stopped)
    #expect(try stage.click(width) >= stopped)
    #expect(!stage.player.playing && stage.sounds.events.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineZoomFollowsJumpsAndKeepsTheRangeAcrossResize() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let stage = try await ZoomStage(fixture, [try fixture.speech(0, length: 40)])
    defer { stage.close() }
    let width = ZoomStage.trackWidth

    #expect(try stage.click(0) == 0)
    #expect(try await stage.key(24, "="))
    #expect(try await stage.key(24, "="))
    stage.player.seek(to: 31)
    try await stage.settle()
    #expect(abs(try stage.click(width / 2) - 31) < 0.05)

    let left = try stage.click(0)
    let right = try stage.click(width)
    try await stage.resize(width: 800)
    #expect(abs(try stage.click(0) - left) < 0.05)
    #expect(abs(try stage.click(800) - right) < 0.05)
    try await stage.resize(width: 300)
    #expect(abs(try stage.click(0) - left) < 0.05)
    #expect(abs(try stage.click(300) - right) < 0.05)
    #expect(!stage.player.playing && stage.ticks.count == 0 && stage.sounds.events.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineZoomReachesSecondsOnLongDaysAndStopsOnShortMoments() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let long = try await ZoomStage(fixture, [try fixture.speech(0, length: 8 * 3_600)])
    defer { long.close() }
    let width = ZoomStage.trackWidth

    #expect(near(try long.click(width) - long.click(0), 8 * 3_600))
    for press in 0..<20 { _ = try await long.key(69, "+", settled: press > 0) }
    let span = try long.click(width) - long.click(0)
    #expect(abs(span - TimelineViewport.shortestSpan) < 0.01)
    let nudge = try long.click(201) - long.click(200)
    #expect(nudge > 0 && nudge < 0.01)
    #expect(try await long.key(82, "0"))
    #expect(near(try long.click(width), 8 * 3_600))

    let short = try await ZoomStage(fixture, [try fixture.moment(5)])
    defer { short.close() }
    #expect(short.length == TimelineStretch.instantDwell)
    for press in 0..<5 { _ = try await short.key(24, "=", settled: press > 0) }
    #expect(near(try short.click(width) - short.click(0), TimelineStretch.instantDwell / 2))
    #expect(!long.player.playing && long.ticks.count == 0 && long.sounds.events.isEmpty)
}

@Test func timelineViewportMatchesTheDefaultLayoutAndClampsEveryGesture() throws {
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func period(_ offset: TimeInterval, _ length: TimeInterval) throws -> TimelinePeriod {
        let record = TranscriptRecord(
            id: Int64(offset) + 1,
            stream: .mic,
            startedAt: start.addingTimeInterval(offset),
            endedAt: start.addingTimeInterval(offset + length),
            text: "Synthetic"
        )
        let item = SearchItem(source: .audio(record), snippet: "", score: 1, foundBy: [.keyword])
        return try #require(TimelinePeriod(item))
    }
    let selection = TimelineSelection(periods: [try period(0, 6), try period(100, 4)])
    let layout = TimelineLayout(selection: selection, width: 526)
    let fit = TimelineViewport(selection: selection, width: 526)

    for x in stride(from: -20, through: 546, by: 7) {
        #expect(fit.offset(x: CGFloat(x)) == layout.offset(x: CGFloat(x)))
    }
    for offset in stride(from: 0.0, through: 10, by: 0.25) {
        #expect(fit.x(offset: offset) == layout.x(offset: offset))
    }
    #expect(fit.ticks().isEmpty)
    let fitted = fit.ticks(fitted: true)
    #expect(!fitted.isEmpty && fitted.allSatisfy { $0.x >= 0 && $0.end <= 526 })
    #expect(fit.panning(by: 300) == .fit)
    #expect(fit.revealing(9) == .fit)

    let wild = TimelineViewport(
        selection: selection,
        width: 526,
        zoom: TimelineZoom(scale: .infinity, lead: -.infinity)
    )
    #expect(wild.zoom == .fit)
    let deep = TimelineViewport(
        selection: selection,
        width: 526,
        zoom: TimelineZoom(scale: 1_000, lead: 2)
    )
    #expect(deep.zoom.scale == deep.maximum && deep.zoom.lead == 1 - 1 / deep.maximum)
    #expect(deep.shows(10) && !deep.shows(0))
    let zoomed = TimelineViewport(
        selection: selection,
        width: 526,
        zoom: fit.zooming(by: 4, at: 263)
    )
    let ticks = zoomed.ticks()
    #expect(!ticks.isEmpty)
    #expect(ticks.allSatisfy { $0.x >= 0 && $0.x <= 526 && $0.end <= 526 && $0.seconds })
    #expect(zip(ticks, ticks.dropFirst()).allSatisfy { $1.time > $0.time && $1.x > $0.x })
    #expect(zoomed.applying(.fit, playhead: 0) == .fit)
    #expect(zoomed.applying(.toggle(at: 100), playhead: 0) == .fit)
    #expect(fit.applying(.toggle(at: 100), playhead: 0).scale == 4)
    let jumped = try #require(zoomed.following(from: zoomed.offset(x: 263), to: 0))
    #expect(TimelineViewport(selection: selection, width: 526, zoom: jumped).shows(0))
}

@MainActor @Test func timelinePatternMarksScreensWithoutPicturesAndUnavailableSound() {
    let screen = TimelineSource.screen(UUID())
    let voice = TimelineSource.speech(.mic, 1)
    #expect(MomentTimelineTracks.isPatterned(screen, hasPictures: false, silent: []))
    #expect(!MomentTimelineTracks.isPatterned(screen, hasPictures: true, silent: []))
    #expect(MomentTimelineTracks.isPatterned(voice, hasPictures: true, silent: [voice]))
    #expect(!MomentTimelineTracks.isPatterned(voice, hasPictures: false, silent: []))
}
