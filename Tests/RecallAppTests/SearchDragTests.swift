import AppKit
import Foundation
import RecallCore
import RecallKit
import SwiftUI
import Testing

@testable import RecallApp

@MainActor
private final class DragStage {
    static let size = NSSize(width: 720, height: 490)

    let marks = SearchSelectionModel()
    let window: NSWindow
    var items: [SearchItem]
    var now: TimeInterval = 1_000
    var opened: [Int] = []
    var reached: [Int] = []
    var pagesLeft = 0
    var demanded = false
    var cursor = 0
    let rows: SearchRowsView
    private var target: NSView?

    init(count: Int) {
        _ = NSApplication.shared
        items = selectionItems(0..<count)
        marks.sync(items: items, scope: selectionScope)
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let scroll = SearchResultsScrollView(marks: marks)
        rows = scroll.rows
        rows.clock = { [unowned self] in self.now }
        rows.open = { [unowned self] in self.opened.append($0) }
        rows.focus = { [unowned self] in
            self.cursor = $0
            self.rows.update(query: "", cursor: $0, completed: selectionScope)
        }
        rows.reachedRow = { [unowned self] index in
            self.reached.append(index)
            if self.pagesLeft > 0, index >= self.items.count - 15 { self.demanded = true }
        }
        scroll.frame = NSRect(origin: .zero, size: Self.size)
        let content = NSView(frame: scroll.frame)
        content.addSubview(scroll)
        window.contentView = content
        rows.update(query: "", cursor: 0, completed: selectionScope)
        content.layoutSubtreeIfNeeded()
    }

    var clip: NSClipView { rows.enclosingScrollView?.contentView ?? NSClipView() }
    var offset: CGFloat { clip.bounds.minY }
    var limit: CGFloat { rows.frame.height - clip.bounds.height }
    var lastVisibleRow: Int { Int((clip.bounds.maxY - 1) / rows.layout.stride) }

    func point(row: Int) -> NSPoint {
        let frame = rows.layout.frame(row, width: rows.bounds.width)
        return rows.convert(NSPoint(x: 240, y: frame.midY), to: nil)
    }

    func below(_ overshoot: CGFloat) -> NSPoint {
        NSPoint(x: 240, y: clip.convert(clip.bounds, to: nil).minY - overshoot)
    }

    func above(_ overshoot: CGFloat) -> NSPoint {
        NSPoint(x: 240, y: clip.convert(clip.bounds, to: nil).maxY + overshoot)
    }

    func send(
        _ type: NSEvent.EventType,
        at point: NSPoint,
        flags: NSEvent.ModifierFlags = []
    ) throws {
        let event = try #require(
            NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: flags,
                timestamp: now,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1
            )
        )
        switch type {
        case .leftMouseDown:
            let content = try #require(window.contentView)
            target = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
            #expect(target === rows)
            target?.mouseDown(with: event)
        case .leftMouseDragged:
            target?.mouseDragged(with: event)
        default:
            target?.mouseUp(with: event)
        }
    }

    func click(row: Int, flags: NSEvent.ModifierFlags = []) throws {
        try send(.leftMouseDown, at: point(row: row), flags: flags)
        try send(.leftMouseUp, at: point(row: row), flags: flags)
    }

    func advance(_ seconds: TimeInterval) {
        for _ in 0..<Int((seconds / 0.05).rounded()) {
            now += 0.05
            rows.tick()
        }
    }

    func shiftArrow(_ delta: Int) {
        let end = marks.lead ?? cursor
        cursor = max(0, min(items.count - 1, end + delta))
        marks.extend(from: end, to: cursor)
        rows.update(query: "", cursor: cursor, completed: selectionScope)
    }

    func scroll(to y: CGFloat) {
        clip.setBoundsOrigin(NSPoint(x: 0, y: y))
        rows.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    func append(_ count: Int) {
        items += selectionItems(items.count..<(items.count + count))
        pagesLeft -= 1
        demanded = false
        marks.sync(items: items, scope: selectionScope)
    }

    func settle() async throws {
        for _ in 0..<400 where rows.isSettling {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!rows.isSettling)
    }

    func close() {
        window.contentView = nil
        window.close()
    }
}

@Test func autoscrollSpeedGrowsWithEdgeProximityAndOvershoot() {
    let ramp = AutoscrollRamp()
    let speeds = [200, 460, 470, 480, 490, 500, 560, 700, 5_000].map {
        ramp.velocity(at: CGFloat($0), top: 0, bottom: 490)
    }
    #expect(speeds[0] == 0)
    #expect(speeds[1] > 0)
    #expect(speeds == speeds.sorted())
    #expect(speeds[4] == ramp.edgeSpeed)
    #expect(speeds[5] - speeds[4] == ramp.gain * 10)
    #expect(speeds[6] - speeds[5] == ramp.gain * 60)
    #expect(speeds[8] == ramp.limit)
    #expect(ramp.velocity(at: 16, top: 0, bottom: 490) == -ramp.edgeSpeed / 2)
    #expect(ramp.velocity(at: -100, top: 0, bottom: 490) == -(ramp.edgeSpeed + ramp.gain * 100))
    #expect(ramp.velocity(at: 1_016, top: 1_000, bottom: 1_490) == -ramp.edgeSpeed / 2)
    #expect(ramp.velocity(at: 5, top: 0, bottom: 0) == 0)
}

@Test func rowGeometryMapsPointsToRows() {
    let layout = SearchRowLayout()
    #expect(layout.height(60) == 4_086)
    #expect(layout.row(at: 0, count: 60) == 0)
    #expect(layout.row(at: 67.9, count: 60) == 0)
    #expect(layout.row(at: 68, count: 60) == 1)
    #expect(layout.row(at: -1, count: 60) == nil)
    #expect(layout.row(at: 60 * 68, count: 60) == nil)
    #expect(layout.row(at: 10, count: 0) == nil)
    #expect(layout.nearestRow(to: -500, count: 60) == 0)
    #expect(layout.nearestRow(to: 1e12, count: 60) == 59)
    #expect(layout.nearestRow(to: 10, count: 0) == nil)
    #expect(layout.rows(from: 100, to: 590, count: 60) == 1..<9)
    #expect(layout.rows(from: 5_000, to: 5_400, count: 60).isEmpty)
}

@Suite(.serialized) @MainActor struct SearchDragTests {
    @Test func dragPastTheBottomEdgeScrollsAndExtendsTheAnchoredRange() throws {
        let stage = DragStage(count: 60)
        defer { stage.close() }
        try stage.send(.leftMouseDown, at: stage.point(row: 2))
        try stage.send(.leftMouseDragged, at: stage.point(row: 4))
        #expect(markedRows(stage.marks) == [2, 3, 4])
        #expect(stage.rows.isAutoscrolling)
        stage.advance(0.5)
        #expect(stage.offset == 0)
        try stage.send(.leftMouseDragged, at: stage.below(40))
        #expect(markedRows(stage.marks) == Array(2...stage.lastVisibleRow))
        stage.advance(1)
        #expect(abs(stage.offset - 820) <= 1)
        #expect(markedRows(stage.marks) == Array(2...stage.lastVisibleRow))
        #expect(stage.lastVisibleRow > 12)
        stage.advance(6)
        #expect(stage.offset == stage.limit)
        #expect(markedRows(stage.marks) == Array(2...59))
        #expect(stage.rows.isAutoscrolling)
        try stage.send(.leftMouseUp, at: stage.below(400))
        #expect(!stage.rows.isAutoscrolling)
        #expect(stage.marks.phase == .idle)
        #expect(markedRows(stage.marks) == Array(2...59))
        #expect(stage.opened.isEmpty)
    }

    @Test func overshootScrollsFasterThanTheEdgeZone() throws {
        var travelled: [CGFloat] = []
        for point in [-20.0, 0.0, 30.0, 150.0] {
            let stage = DragStage(count: 200)
            defer { stage.close() }
            try stage.send(.leftMouseDown, at: stage.point(row: 1))
            try stage.send(.leftMouseDragged, at: stage.below(point))
            stage.advance(1)
            travelled.append(stage.offset)
        }
        #expect(abs(travelled[0] - 97.5) <= 1)
        #expect(abs(travelled[1] - 260) <= 1)
        #expect(abs(travelled[2] - 680) <= 1)
        #expect(abs(travelled[3] - 2_360) <= 1)
    }

    @Test func reversedDragPastTheTopEdgeScrollsUpAndKeepsTheAnchor() throws {
        let stage = DragStage(count: 60)
        defer { stage.close() }
        stage.scroll(to: stage.limit)
        try stage.send(.leftMouseDown, at: stage.point(row: 57))
        try stage.send(.leftMouseDragged, at: stage.above(90))
        stage.advance(1)
        #expect(stage.offset < stage.limit - 1_000)
        let first = Int(stage.offset / stage.rows.layout.stride)
        #expect(markedRows(stage.marks) == Array(first...57))
        stage.advance(4)
        #expect(stage.offset == 0)
        #expect(markedRows(stage.marks) == Array(0...57))
        #expect(stage.marks.selection.anchor == stage.marks.rows.ids[57])
        try stage.send(.leftMouseDragged, at: stage.point(row: 3))
        #expect(markedRows(stage.marks) == Array(3...57))
        try stage.send(.leftMouseUp, at: stage.above(300))
        #expect(markedRows(stage.marks) == Array(3...57))
        #expect(!stage.rows.isAutoscrolling)
        #expect(stage.opened.isEmpty)
    }

    @Test func aDragHeldBelowTheListKeepsAskingAndExtendsAsPagesAppend() async throws {
        let stage = DragStage(count: 30)
        defer { stage.close() }
        stage.pagesLeft = 3
        let anchor = stage.marks.rows.ids[2]
        try stage.send(.leftMouseDown, at: stage.point(row: 2))
        try stage.send(.leftMouseDragged, at: stage.below(60))
        stage.advance(3)
        #expect(stage.offset == stage.limit)
        #expect(markedRows(stage.marks) == Array(2...29))
        for page in 1...3 {
            stage.demanded = false
            let asked = stage.reached.count
            stage.advance(0.6)
            #expect(stage.reached.count >= asked + 2)
            #expect(stage.reached.last == stage.items.count - 1)
            #expect(stage.demanded)
            stage.append(20)
            if page == 2 { try await stage.settle() }
            stage.advance(3)
            #expect(stage.items.count == 30 + page * 20)
            #expect(stage.offset == stage.limit)
            #expect(markedRows(stage.marks) == Array(2..<stage.items.count))
            #expect(stage.marks.selection.anchor == anchor)
        }
        let asked = stage.reached.count
        stage.advance(1)
        #expect(stage.reached.count > asked)
        #expect(!stage.demanded)
        #expect(markedRows(stage.marks) == Array(2...89))
        #expect(stage.rows.isAutoscrolling)
        try stage.send(.leftMouseUp, at: stage.below(60))
        let released = stage.reached.count
        stage.advance(1)
        #expect(stage.reached.count == released)
        #expect(markedRows(stage.marks) == Array(2...89))
    }

    @Test func releaseOutsideThePanelKeepsTheHighlightAndLateEventsAreIgnored() throws {
        let stage = DragStage(count: 40)
        defer { stage.close() }
        try stage.send(.leftMouseDown, at: stage.point(row: 1))
        try stage.send(.leftMouseDragged, at: NSPoint(x: 1_400, y: -260))
        stage.advance(0.4)
        #expect(stage.offset > 0)
        try stage.send(.leftMouseUp, at: NSPoint(x: 1_400, y: -260))
        let offset = stage.offset
        let kept = markedRows(stage.marks)
        #expect(kept == Array(1...stage.lastVisibleRow))
        stage.advance(1)
        try stage.send(.leftMouseDragged, at: stage.point(row: 30))
        try stage.send(.leftMouseUp, at: stage.point(row: 30))
        stage.advance(1)
        #expect(stage.offset == offset)
        #expect(markedRows(stage.marks) == kept)
        #expect(stage.opened.isEmpty)
    }

    @Test func escapeDuringADragStopsScrollingAndRestoresTheEarlierSelection() throws {
        let stage = DragStage(count: 60)
        defer { stage.close() }
        try stage.click(row: 5, flags: .command)
        try stage.send(.leftMouseDown, at: stage.point(row: 1))
        try stage.send(.leftMouseDragged, at: stage.below(80))
        stage.advance(0.5)
        #expect(stage.rows.isAutoscrolling)
        #expect(markedRows(stage.marks).count > 8)
        let offset = stage.offset
        #expect(stage.marks.escape())
        #expect(!stage.rows.isAutoscrolling)
        #expect(markedRows(stage.marks) == [5])
        stage.advance(1)
        try stage.send(.leftMouseDragged, at: stage.below(200))
        stage.advance(1)
        try stage.send(.leftMouseUp, at: stage.point(row: 9))
        #expect(stage.offset == offset)
        #expect(markedRows(stage.marks) == [5])
        #expect(stage.opened.isEmpty)
    }

    @Test func losingKeyStatusOrTheAppStopsADragAtOnce() throws {
        for name in [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification] {
            let stage = DragStage(count: 60)
            defer { stage.close() }
            try stage.send(.leftMouseDown, at: stage.point(row: 2))
            try stage.send(.leftMouseDragged, at: stage.below(80))
            stage.advance(0.5)
            let offset = stage.offset
            let kept = markedRows(stage.marks)
            #expect(offset > 0)
            let window = name == NSWindow.didResignKeyNotification
            NotificationCenter.default.post(
                name: name,
                object: window ? stage.window : NSApplication.shared
            )
            #expect(!stage.rows.isAutoscrolling)
            #expect(stage.marks.phase == .idle)
            stage.advance(1)
            try stage.send(.leftMouseDragged, at: stage.below(300))
            try stage.send(.leftMouseUp, at: stage.point(row: 8))
            #expect(stage.offset == offset)
            #expect(markedRows(stage.marks) == kept)
            #expect(stage.opened.isEmpty)
        }
    }

    @Test func aPlainClickOpensOneRowAndModifiersBuildGaps() throws {
        let stage = DragStage(count: 40)
        defer { stage.close() }
        try stage.click(row: 1)
        #expect(stage.opened == [1])
        #expect(markedRows(stage.marks).isEmpty)
        try stage.send(.leftMouseDown, at: stage.point(row: 2))
        var nudged = stage.point(row: 2)
        nudged.x += 3
        try stage.send(.leftMouseDragged, at: nudged)
        try stage.send(.leftMouseUp, at: nudged)
        #expect(stage.opened == [1, 2])
        #expect(!stage.rows.isAutoscrolling)
        try stage.click(row: 3, flags: .command)
        try stage.click(row: 6, flags: [.command, .capsLock])
        try stage.click(row: 4, flags: .shift)
        #expect(markedRows(stage.marks) == [3, 4, 5, 6])
        try stage.click(row: 5, flags: .command)
        #expect(markedRows(stage.marks) == [3, 4, 6])
        #expect(stage.marks.summary.gaps == 1)
        #expect(stage.opened == [1, 2])
        try stage.click(row: 0)
        #expect(stage.opened == [1, 2, 0])
        #expect(markedRows(stage.marks) == [3, 4, 6])
    }

    @Test func scrollingUnderAHeldPointerMovesTheRangeEnd() async throws {
        let stage = DragStage(count: 60)
        defer { stage.close() }
        try stage.send(.leftMouseDown, at: stage.point(row: 1))
        try stage.send(.leftMouseDragged, at: stage.point(row: 3))
        stage.scroll(to: 680)
        try await stage.settle()
        #expect(markedRows(stage.marks) == Array(1...13))
        stage.scroll(to: 0)
        try await stage.settle()
        #expect(markedRows(stage.marks) == [1, 2, 3])
        try stage.send(.leftMouseUp, at: stage.point(row: 3))
        stage.scroll(to: 680)
        try await stage.settle()
        #expect(markedRows(stage.marks) == [1, 2, 3])
    }

    @Test func aModifierClickAtTheEdgeMarksOnlyThatRowAndScrollsOnlyToRevealIt() throws {
        let stage = DragStage(count: 60)
        defer { stage.close() }
        let low = NSPoint(x: 240, y: 20)
        try stage.send(.leftMouseDown, at: low, flags: .command)
        #expect(!stage.rows.isAutoscrolling)
        stage.advance(1)
        try stage.send(.leftMouseDragged, at: NSPoint(x: 242, y: 19), flags: .command)
        stage.advance(1)
        #expect(!stage.rows.isAutoscrolling)
        try stage.send(.leftMouseUp, at: low, flags: .command)
        #expect(stage.offset == 0)
        #expect(markedRows(stage.marks) == [6])
        let lower = NSPoint(x: 240, y: 6)
        try stage.send(.leftMouseDown, at: lower, flags: .shift)
        stage.advance(1)
        #expect(stage.offset == 0)
        try stage.send(.leftMouseUp, at: lower, flags: .shift)
        #expect(stage.offset == 52)
        #expect(stage.cursor == 7)
        #expect(markedRows(stage.marks) == [6, 7])
        #expect(stage.opened.isEmpty)
    }

    @Test func aHeldModifierPressIgnoresScrollingAndTheListReturnsToItOnRelease() async throws {
        let stage = DragStage(count: 60)
        defer { stage.close() }
        let held = stage.point(row: 3)
        try stage.send(.leftMouseDown, at: held, flags: .command)
        stage.scroll(to: 680)
        try await stage.settle()
        #expect(markedRows(stage.marks) == [3])
        try stage.send(.leftMouseUp, at: held, flags: .command)
        #expect(markedRows(stage.marks) == [3])
        #expect(stage.cursor == 3)
        #expect(stage.offset == 204)
    }

    @Test func theMovingEndStaysVisibleWhenTheListShrinks() throws {
        let stage = DragStage(count: 60)
        defer { stage.close() }
        try stage.click(row: 6, flags: .command)
        #expect(stage.offset == 0)
        let scroll = try #require(stage.rows.enclosingScrollView)
        scroll.setFrameSize(NSSize(width: 720, height: 453))
        scroll.layoutSubtreeIfNeeded()
        #expect(stage.offset == 21)
        scroll.setFrameSize(DragStage.size)
        scroll.layoutSubtreeIfNeeded()
        #expect(stage.offset == 21)
        stage.marks.clear()
        scroll.setFrameSize(NSSize(width: 720, height: 300))
        scroll.layoutSubtreeIfNeeded()
        #expect(stage.offset == 21)
    }

    @Test func aShortListKeepsAskingWhileADragRestsOnItsLastRow() throws {
        let stage = DragStage(count: 4)
        defer { stage.close() }
        #expect(stage.limit == 0)
        try stage.send(.leftMouseDown, at: stage.point(row: 1))
        try stage.send(.leftMouseDragged, at: NSPoint(x: 240, y: 150))
        #expect(markedRows(stage.marks) == [1, 2, 3])
        let asked = stage.reached.count
        stage.advance(1)
        #expect(stage.reached.count >= asked + 3)
        #expect(stage.reached.last == 3)
        try stage.send(.leftMouseDragged, at: stage.point(row: 2))
        let moved = stage.reached.count
        stage.advance(1)
        #expect(stage.reached.count == moved)
        try stage.send(.leftMouseUp, at: stage.point(row: 2))
        #expect(markedRows(stage.marks) == [1, 2])
    }

    @Test func theRealTimerScrollsWhileHeldAndStopsOnRelease() async throws {
        let stage = DragStage(count: 400)
        defer { stage.close() }
        stage.rows.clock = { ProcessInfo.processInfo.systemUptime }
        try stage.send(.leftMouseDown, at: stage.point(row: 1))
        try stage.send(.leftMouseDragged, at: stage.below(150))
        for _ in 0..<40 where stage.offset < 60 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(stage.offset >= 60)
        try stage.send(.leftMouseUp, at: stage.below(150))
        let offset = stage.offset
        let kept = markedRows(stage.marks)
        try await Task.sleep(for: .milliseconds(150))
        #expect(stage.offset == offset)
        #expect(markedRows(stage.marks) == kept)
        #expect(kept.first == 1)
    }

    @Test func visibleAndDraggedEdgesAreReported() async throws {
        let stage = DragStage(count: 60)
        defer { stage.close() }
        try await stage.settle()
        #expect(stage.reached == [7])
        stage.scroll(to: 340)
        try await stage.settle()
        #expect(stage.reached == [7, 12])
        stage.rows.update(query: "", cursor: 30, completed: selectionScope)
        #expect(stage.offset == 1_616)
        #expect(stage.reached == [7, 12])
        try await stage.settle()
        #expect(stage.reached == [7, 12, 30])
        try stage.send(.leftMouseDown, at: stage.point(row: 26))
        try stage.send(.leftMouseDragged, at: stage.point(row: 28))
        #expect(stage.reached == [7, 12, 30, 28])
        try stage.send(.leftMouseUp, at: stage.point(row: 28))
        stage.rows.update(query: "next", cursor: 0, completed: SearchRequest(query: "next"))
        #expect(stage.offset == 0)
    }

<<<<<<< 8f7248abbfc6b1caf4b75597dd61f57e6b92f1d8
    @Test func accessibilityActionsReachTheMomentThatWasRead() throws {
        let stage = DragStage(count: 6)
        defer { stage.close() }
        let children = try #require(stage.rows.accessibilityChildren() as? [SearchRowElement])
        let read = children[2]
        let label = read.accessibilityLabel()
        let actions = try #require(read.accessibilityCustomActions())
        let gone = children[4]
        let lost = try #require(gone.accessibilityCustomActions())
        let old = stage.items
        stage.marks.sync(
            items: [old[5], old[0], old[1], old[3], old[2]],
            scope: SearchRequest(query: "next")
        )

        #expect(read.accessibilityLabel() == label)
        #expect(actions[0].handler?() == true)
        #expect(markedRows(stage.marks) == [4])
        #expect(read.isAccessibilitySelected())
        read.setAccessibilitySelected(false)
        #expect(markedRows(stage.marks).isEmpty)
        #expect(read.accessibilityPerformPress())
        #expect(stage.opened == [4])

        #expect(gone.accessibilityLabel() == nil)
        #expect(!gone.accessibilityPerformPress())
        for action in lost { #expect(action.handler?() == false) }
        gone.setAccessibilitySelected(true)
        #expect(markedRows(stage.marks).isEmpty)
        #expect(stage.opened == [4])
        let now = try #require(stage.rows.accessibilityChildren() as? [SearchRowElement])
        #expect(now.map(\.index) == [0, 1, 2, 3, 4])
        #expect(now[4] === read)
    }

    @Test func newSpeechWithAReusedNumberIsNotTheSpeechThatWasRead() throws {
        let stage = DragStage(count: 5)
        defer { stage.close() }
        let children = try #require(stage.rows.accessibilityChildren() as? [SearchRowElement])
        let read = children[4]
        let actions = try #require(read.accessibilityCustomActions())
        guard case .audio(var line) = stage.items[4].source else { return }
        line.startedAt += 600
        line.endedAt += 600
        line.text = "New speech"
        var next = stage.items
        next[4] = SearchItem(source: .audio(line), snippet: line.text, score: 0, foundBy: [])
        stage.marks.sync(items: next, scope: selectionScope)

        #expect(read.accessibilityLabel() == nil)
        #expect(!read.accessibilityPerformPress())
        for action in actions { #expect(action.handler?() == false) }
        #expect(markedRows(stage.marks).isEmpty && stage.opened.isEmpty)
        let now = try #require(stage.rows.accessibilityChildren() as? [SearchRowElement])
        #expect(now[4] !== read && now[3] === children[3])
        #expect(now[4].accessibilityLabel()?.hasSuffix("New speech") == true)
    }

    @Test func removingFromAClearedSelectionNeverAdds() throws {
        let stage = DragStage(count: 6)
        defer { stage.close() }
        let children = try #require(stage.rows.accessibilityChildren() as? [SearchRowElement])
        stage.marks.toggle(at: 2)
        let action = try #require(children[2].accessibilityCustomActions()?.first)
        #expect(action.name == "Remove from selection")
        stage.marks.clear()
        #expect(action.handler?() == true)
        #expect(markedRows(stage.marks).isEmpty)
=======
    @Test func aNewListStartsAtTheTopOrAtThePickedRowAndAsksForMoreAgain() async throws {
        let stage = DragStage(count: 40)
        defer { stage.close() }
        let early = SearchRequest(query: "plan", mode: .keyword, limit: 40)
        let full = SearchRequest(query: "plan", mode: .hybrid, limit: 40)
        stage.rows.update(query: "plan", cursor: 0, completed: early)
        try await stage.settle()
        let reached = stage.reached.count

        stage.rows.update(query: "plan", cursor: 0, completed: full)
        #expect(stage.offset == 0)
        try await stage.settle()
        #expect(stage.reached.count == reached + 1)

        stage.rows.update(query: "plan b", cursor: 30, completed: SearchRequest(query: "plan b"))
        #expect(stage.offset > 0)
        #expect(stage.lastVisibleRow >= 30)
>>>>>>> 0e6380eecc3ddda05abfb1cd1cc6027645a3d00a
    }

    @Test func rowsAreExposedToAccessibilityWithSelectionAndActions() throws {
        let stage = DragStage(count: 30)
        defer { stage.close() }
        let children = try #require(stage.rows.accessibilityChildren() as? [SearchRowElement])
        #expect(stage.rows.accessibilityRole() == .list)
        #expect(children.count == 30)
        #expect(children[3].accessibilityIdentifier() == "recall.search.row.3")
        #expect(children[3].accessibilityRole() == .button)
        #expect(children[3].isAccessibilityElement())
        #expect(children[3].accessibilityParent() as? SearchRowsView === stage.rows)
        let onScreen = stage.window.convertPoint(toScreen: stage.point(row: 3))
        #expect(stage.rows.accessibilityHitTest(onScreen) as? SearchRowElement === children[3])
        #expect(children[3].accessibilityLabel()?.hasPrefix("Notes  ·  Draft 3, ") == true)
        #expect(children[3].accessibilityLabel()?.hasSuffix(", Screen note 3") == true)
        var grouped = stage.items
        grouped[3].snippet = "Screen **note** 3"
        grouped[3].similar = 2
        stage.marks.sync(items: grouped, scope: selectionScope)
        let label = try #require(children[3].accessibilityLabel())
        #expect(label.hasPrefix("Notes  ·  Draft 3, 2 similar moments, "))
        #expect(label.hasSuffix(", Screen note 3"))
        #expect(children[0].isAccessibilitySelected())
        #expect(stage.rows.accessibilityVisibleChildren()?.count == 8)
        children[3].setAccessibilitySelected(true)
        #expect(markedRows(stage.marks) == [3])
        #expect(!children[0].isAccessibilitySelected())
        let actions = try #require(children[6].accessibilityCustomActions())
        #expect(
            actions.map(\.name) == [
                "Add to selection", "Select through here", "Show in Timeline", "Copy text",
            ]
        )
        #expect(actions[1].handler?() == true)
        #expect(markedRows(stage.marks) == [3, 4, 5, 6])
        #expect(children[4].accessibilityCustomActions()?.first?.name == "Remove from selection")
        stage.rows.setAccessibilitySelectedChildren([children[1], children[9]])
        #expect(markedRows(stage.marks) == [1, 9])
        let selected = try #require(
            stage.rows.accessibilitySelectedChildren() as? [SearchRowElement]
        )
        #expect(selected.map(\.index) == [1, 9])
        #expect(children[9].accessibilityPerformPress())
        #expect(stage.opened == [9])
        stage.append(10)
        let grown = try #require(stage.rows.accessibilityChildren() as? [SearchRowElement])
        #expect(grown.count == 40)
        #expect(grown[9] === children[9])
        #expect(children[2].accessibilityFrame().height == 66)
    }

    @Test func aTrailerRowExtendsTheListAndKeepsItsOwnClicks() throws {
        let stage = DragStage(count: 20)
        defer { stage.close() }
        let height = stage.rows.frame.height
        stage.rows.update(
            query: "",
            cursor: 0,
            completed: selectionScope,
            trailer: AnyView(
                Button("Try again") {}.frame(maxWidth: .infinity, maxHeight: .infinity)
            ),
            trailerHeight: 44
        )
        #expect(stage.rows.frame.height == height + 44)
        #expect(stage.rows.accessibilityChildren()?.count == 21)
        #expect(stage.rows.accessibilityChildren()?.last is NSView)
        stage.scroll(to: stage.limit)
        #expect(stage.rows.accessibilityVisibleChildren()?.last is NSView)
        let inside = NSPoint(x: 240, y: stage.rows.layout.rowsHeight(20) + 22)
        let content = try #require(stage.window.contentView)
        let hit = content.hitTest(stage.rows.convert(inside, to: nil))
        #expect(hit != nil)
        #expect(hit !== stage.rows)
        try stage.send(.leftMouseDown, at: stage.point(row: 19))
        try stage.send(.leftMouseDragged, at: stage.below(60))
        stage.advance(1)
        #expect(markedRows(stage.marks) == [19])
        try stage.send(.leftMouseUp, at: stage.below(60))
        stage.rows.update(query: "", cursor: 0, completed: selectionScope)
        #expect(stage.rows.frame.height == height)
    }

    @Test func theHostedPanelOpensOnClickAndMarksOnDrag() async throws {
        _ = NSApplication.shared
        let model = SearchPanelModel()
        let items = selectionItems(0..<40)
        model.accept(SearchResponse(items: items, mode: .keyword), for: model.request)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: DragStage.size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            window.contentView = nil
            window.close()
        }
        let host = NSHostingView(
            rootView: SearchPanelView(
                model: model,
                marks: model.marks,
                canAccess: { _ in true },
                dismiss: {}
            )
        )
        host.frame = NSRect(origin: .zero, size: DragStage.size)
        window.contentView = host
        var rows: SearchRowsView?
        for _ in 0..<80 where rows == nil {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
            rows = host.firstDescendant(SearchRowsView.self)
        }
        let list = try #require(rows)
        func send(_ type: NSEvent.EventType, row: Int) throws {
            let frame = list.layout.frame(row, width: list.bounds.width)
            let point = list.convert(NSPoint(x: 240, y: frame.midY), to: nil)
            let event = try #require(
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
            let target = host.hitTest(host.superview?.convert(point, from: nil) ?? point)
            #expect(target === list)
            switch type {
            case .leftMouseDown: list.mouseDown(with: event)
            case .leftMouseDragged: list.mouseDragged(with: event)
            default: list.mouseUp(with: event)
            }
        }
        #expect(list.enclosingScrollView?.frame.height ?? 0 > 200)
        try send(.leftMouseDown, row: 1)
        try send(.leftMouseUp, row: 1)
        #expect(model.detail == items[1])
        #expect(model.selection == 1)
        model.back()
        try send(.leftMouseDown, row: 2)
        try send(.leftMouseDragged, row: 4)
        try send(.leftMouseUp, row: 4)
        #expect(markedRows(model.marks) == [2, 3, 4])
        #expect(model.selection == 4)
        #expect(model.detail == nil)
        #expect(model.marks.summary.count == 3)
    }

    @Test func aRebuiltListReturnsToWhereTheUserLeftItAndKeepsItsMarks() throws {
        let stage = DragStage(count: 60)
        defer { stage.close() }
        stage.marks.toggle(at: 2)
        stage.marks.toggle(at: 5)
        stage.scroll(to: 820)
        let rebuilt = SearchResultsScrollView(marks: stage.marks)
        rebuilt.rows.update(query: "", cursor: 40, completed: selectionScope)
        #expect(rebuilt.contentView.bounds.minY == 0)
        rebuilt.frame = NSRect(origin: .zero, size: DragStage.size)
        let content = try #require(stage.window.contentView)
        content.addSubview(rebuilt)
        content.layoutSubtreeIfNeeded()
        #expect(rebuilt.contentView.bounds.minY == 820)
        #expect(markedRows(stage.marks) == [2, 5])
        rebuilt.rows.update(query: "", cursor: 40, completed: selectionScope)
        content.layoutSubtreeIfNeeded()
        #expect(rebuilt.contentView.bounds.minY == 820)
        var wider = selectionScope
        wider.limit = 80
        rebuilt.rows.update(query: "", cursor: 40, completed: wider)
        #expect(rebuilt.contentView.bounds.minY == 820)
        rebuilt.rows.update(query: "", cursor: 41, completed: wider)
        #expect(rebuilt.contentView.bounds.minY == 2_364)
        var other = selectionScope
        other.query = "plan"
        stage.marks.sync(items: stage.items, scope: other)
        #expect(stage.marks.viewport == nil)
        #expect(markedRows(stage.marks).isEmpty)
        let unseen = SearchSelectionModel()
        unseen.sync(items: stage.items, scope: other)
        let fresh = SearchResultsScrollView(marks: unseen)
        fresh.rows.update(query: "plan", cursor: 12, completed: other)
        fresh.frame = NSRect(origin: .zero, size: DragStage.size)
        content.addSubview(fresh)
        content.layoutSubtreeIfNeeded()
        #expect(fresh.contentView.bounds.minY == 392)
    }

    @Test func shiftArrowAfterAScrolledDragContinuesFromTheMovingEnd() throws {
        let stage = DragStage(count: 60)
        defer { stage.close() }
        try stage.send(.leftMouseDown, at: stage.point(row: 2))
        try stage.send(.leftMouseDragged, at: stage.below(40))
        stage.advance(1)
        try stage.send(.leftMouseUp, at: stage.below(400))
        #expect(markedRows(stage.marks) == Array(2...19))
        #expect(stage.marks.lead == 19)
        #expect(stage.cursor == 19)
        #expect(stage.offset == 868)
        stage.shiftArrow(1)
        #expect(markedRows(stage.marks) == Array(2...20))
        #expect(stage.cursor == 20)
        #expect(stage.offset == 936)
        stage.shiftArrow(-1)
        stage.shiftArrow(-1)
        #expect(markedRows(stage.marks) == Array(2...18))
        #expect(stage.marks.selection.anchor == stage.marks.rows.ids[2])

        stage.scroll(to: stage.limit)
        try stage.send(.leftMouseDown, at: stage.point(row: 57))
        try stage.send(.leftMouseDragged, at: stage.above(90))
        stage.advance(1)
        try stage.send(.leftMouseUp, at: stage.above(300))
        #expect(markedRows(stage.marks) == Array(30...57))
        #expect(stage.marks.lead == 30)
        #expect(stage.cursor == 30)
        #expect(stage.offset == 2_040)
        stage.shiftArrow(-1)
        #expect(markedRows(stage.marks) == Array(29...57))
        #expect(stage.offset == 1_972)
        stage.shiftArrow(1)
        stage.shiftArrow(1)
        #expect(markedRows(stage.marks) == Array(31...57))
        stage.append(10)
        #expect(stage.marks.lead == 31)
        stage.shiftArrow(-1)
        #expect(markedRows(stage.marks) == Array(30...57))
        #expect(stage.marks.selection.anchor == stage.marks.rows.ids[57])

        try stage.send(.leftMouseDown, at: stage.point(row: 33))
        try stage.send(.leftMouseDragged, at: stage.point(row: 35))
        #expect(stage.marks.escape())
        stage.shiftArrow(-1)
        #expect(markedRows(stage.marks) == Array(29...57))
        try stage.click(row: 33, flags: .command)
        #expect(markedRows(stage.marks) == Array(29...32) + Array(34...57))
        stage.shiftArrow(1)
        #expect(markedRows(stage.marks) == Array(29...57))
        #expect(stage.cursor == 34)
    }

    @Test func aPressOnBlankSpaceOrAcrossARowEdgeStaysAClickUnderTheSlop() throws {
        let stage = DragStage(count: 3)
        defer { stage.close() }
        try stage.click(row: 1, flags: .command)
        let blank = NSPoint(x: 240, y: 120)
        try stage.send(.leftMouseDown, at: blank)
        try stage.send(.leftMouseDragged, at: NSPoint(x: 241, y: 120))
        #expect(markedRows(stage.marks) == [1])
        try stage.send(.leftMouseUp, at: NSPoint(x: 241, y: 120))
        #expect(markedRows(stage.marks).isEmpty)
        let edge = stage.rows.convert(NSPoint(x: 240, y: 67), to: nil)
        try stage.send(.leftMouseDown, at: edge)
        try stage.send(.leftMouseDragged, at: NSPoint(x: edge.x, y: edge.y - 2))
        try stage.send(.leftMouseUp, at: NSPoint(x: edge.x, y: edge.y - 2))
        #expect(markedRows(stage.marks).isEmpty)
        #expect(stage.opened.isEmpty)
        #expect(!stage.rows.isAutoscrolling)
        let below = NSPoint(x: edge.x, y: edge.y - 2)
        try stage.send(.leftMouseDown, at: edge, flags: .command)
        try stage.send(.leftMouseDragged, at: below, flags: .command)
        try stage.send(.leftMouseUp, at: below, flags: .command)
        #expect(markedRows(stage.marks) == [0])
        #expect(stage.cursor == 0)
    }
}

extension NSView {
    fileprivate func firstDescendant<View: NSView>(_ type: View.Type) -> View? {
        for subview in subviews {
            if let match = subview as? View ?? subview.firstDescendant(type) { return match }
        }
        return nil
    }
}
