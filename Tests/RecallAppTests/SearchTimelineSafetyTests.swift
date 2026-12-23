import AppKit
import Foundation
import RecallKit
import RecallProcessTestSupport
import Testing

@testable import RecallApp

@MainActor
private final class KeySink: NSView {
    var typed: [String] = []
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        typed.append(event.characters ?? "")
    }
}

@MainActor
private func descendant<View: NSView>(_ type: View.Type, in view: NSView) -> View? {
    if let match = view as? View { return match }
    for child in view.subviews {
        if let match = descendant(type, in: child) { return match }
    }
    return nil
}

extension SearchDragTests {
    @Test(.timeLimit(.minutes(10)))
    func oneClickOnTheChevronOrItsPaddingReturnsToTheMarkedSearch() async throws {
        let active = NSApplication.shared.isActive
        let request = SearchRequest(query: "Ticket", kind: .screen, app: "Browser", limit: 40)
        let stage = try await PagedStage(hosted: true, screens: 52, request: request)
        let model = stage.model
        let window = stage.window
        defer {
            stage.panel.dismiss()
            window.makeFirstResponder(nil)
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
        let host = try #require(window.contentView)
        let field = try #require(descendant(NSTextField.self, in: host))
        func send(_ type: NSEvent.EventType, _ point: NSPoint) throws {
            window.sendEvent(try stage.mouse(type, at: point))
        }
        func click(_ point: NSPoint) throws {
            try send(.leftMouseDown, point)
            try send(.leftMouseUp, point)
        }
        func target(at point: NSPoint) -> NSView? {
            host.hitTest(host.superview?.convert(point, from: nil) ?? point)
        }

        stage.scroll(to: 8 * stage.rows.layout.stride)
        try await settledLayout(stage)
        try send(.leftMouseDown, stage.point(row: 9))
        try send(.leftMouseDragged, stage.point(row: 10))
        try send(.leftMouseDragged, stage.point(row: 11))
        try send(.leftMouseUp, stage.point(row: 11))
        try await settledLayout(stage)
        try #require(markedRows(stage.marks) == [9, 10, 11])
        let offset = stage.offset
        let marked = stage.marks.selection
        let cursor = model.selection
        try #require(offset > 0)

        let offsets: [(CGFloat, CGFloat)] = [
            (0, 0), (-2, 7), (-12, 0), (12, 0), (0, -13), (0, 13),
            (-20, 20), (20, 20), (-20, -20), (20, -20),
        ]
        for (index, (dx, dy)) in offsets.enumerated() {
            let pinned = !index.isMultiple(of: 2)
            stage.panel.keepOpen.on = pinned
            let focus = model.focus
            let list = stage.clip.convert(stage.clip.bounds, to: nil)
            let viewTimeline = NSPoint(x: list.maxX - 90, y: list.minY - 18)
            try click(viewTimeline)
            try await settledLayout(stage)
            let session = try #require(model.timeline)
            #expect(session.items.map(\.rowKey) == model.items[9...11].map(\.rowKey))
            let expanded = index == offsets.count - 1
            if expanded {
                let anchor = try #require(descendant(TimelineWindowSize.Anchor.self, in: host))
                anchor.visible = { _ in NSRect(x: -31_000, y: -31_000, width: 2400, height: 1800) }
                try #require(stage.panel.handle(3))
                try await settledLayout(stage)
                try #require(window.frame.size == TimelineWindowSize.expandedSize)
                try await waitUntil("the timeline to load") {
                    try await settledLayout(stage)
                    return session.player.canShow
                }
                try #require(session.player.sound == .muted)
                try #require(stage.panel.handle(49) && session.player.playing)
            }
            let grip = try #require(descendant(PanelGrip.Handle.self, in: host))
            let strip = grip.convert(grip.bounds, to: nil)
            let center = NSPoint(x: host.bounds.minX + 26, y: host.bounds.maxY - 30)
            if expanded {
                let drag = NSPoint(x: strip.minX + 12, y: strip.midY)
                try #require(target(at: drag) === grip)
                try click(
                    NSPoint(x: host.bounds.minX + PanelMetrics.backCorner + 4, y: center.y)
                )
                try #require(model.timeline === session)
                try click(drag)
                try #require(model.timeline === session)
            }
            let press = NSPoint(x: center.x + dx, y: center.y + dy)
            let down = try stage.mouse(.leftMouseDown, at: press)
            let view = try #require(target(at: press))
            #expect(view !== grip && view.acceptsFirstMouse(for: down), "Back at \(press)")
            window.sendEvent(down)
            #expect(model.timeline === session)
            try send(.leftMouseUp, press)
            try #require(model.timeline == nil && model.detail == nil, "Back at \(press)")
            host.layoutSubtreeIfNeeded()
            let editor = try #require(field.currentEditor())
            #expect(window.firstResponder === editor)
            try await settledLayout(stage)
            #expect(model.focus == focus + 1 && window.firstResponder === editor)
            #expect(!session.player.playing && session.player.evidence == nil)
            #expect(model.request == request && model.selection == cursor)
            #expect(stage.marks.selection == marked && stage.offset == offset)
            #expect(window.frame.size == PagedStage.size && stage.panel.keepOpen.on == pinned)
            #expect(try hit(stage, row: 10) === stage.rows)
            #expect(!window.isKeyWindow && NSApp.isActive == active)
        }
    }

    private func settledLayout(_ stage: PagedStage) async throws {
        try await stage.settle()
        stage.window.contentView?.layoutSubtreeIfNeeded()
    }

    private func markRows(_ stage: PagedStage, _ first: Int, _ last: Int) async throws {
        try stage.send(.leftMouseDown, at: stage.point(row: first))
        try stage.send(.leftMouseDragged, at: stage.point(row: first + 1))
        try stage.send(.leftMouseDragged, at: stage.point(row: last))
        try stage.send(.leftMouseUp, at: stage.point(row: last))
        try await settledLayout(stage)
        try #require(markedRows(stage.marks) == Array(first...last))
    }

    private func openTimeline(_ stage: PagedStage) throws -> TimelineSession {
        let access = stage.access
        let selected = try #require(
            stage.marks.handoff(context: stage.search.context) { _ in access.allowed }
        )
        let open = try #require(stage.panel.actions(stage.model).viewTimeline)
        open(selected)
        return try #require(stage.model.timeline)
    }

    private func hit(_ stage: PagedStage, row: Int) throws -> NSView? {
        let host = try #require(stage.window.contentView)
        let point = stage.point(row: row)
        return host.hitTest(host.superview?.convert(point, from: nil) ?? point)
    }

    @Test(.timeLimit(.minutes(10)))
    func theHiddenListTakesNoPointerInputUnderTheTimeline() async throws {
        let stage = try await PagedStage(hosted: true)
        defer { stage.close() }
        let model = stage.model
        try await stage.settle()
        try await markRows(stage, 1, 3)
        try #require(try hit(stage, row: 2) === stage.rows)
        let marked = stage.marks.selection
        let cursor = model.selection

        let session = try openTimeline(stage)
        try await settledLayout(stage)
        for row in 0..<4 {
            let target = try hit(stage, row: row)
            #expect(target !== stage.rows)
            #expect(target.map { $0.isDescendant(of: stage.rows) } != true)
        }
        #expect(model.timeline === session)
        #expect(stage.marks.selection == marked)
        #expect(model.selection == cursor)
        #expect(model.detail == nil)

        #expect(stage.panel.handle(53))
        try await settledLayout(stage)
        #expect(try hit(stage, row: 2) === stage.rows)
        #expect(stage.marks.selection == marked)
    }

    @Test(.timeLimit(.minutes(10)), arguments: [false, true])
    func anExpandedTimelineReturnsToTheSearchSizeAndScrollOnEscapeOrBack(atEnd: Bool) async throws {
        let stage = try await PagedStage(hosted: true)
        defer { stage.close() }
        let model = stage.model
        try await stage.settle()
        for _ in 0..<10 where model.hasMore && (atEnd || model.items.count < 120) {
            stage.scroll(to: stage.limit)
            try await stage.settle()
            try await stage.load()
        }
        if atEnd {
            #expect(!model.hasMore)
            stage.scroll(to: stage.limit)
        } else {
            stage.scroll(to: 60 * stage.rows.layout.stride)
        }
        try await settledLayout(stage)
        let top = Int((stage.offset / stage.rows.layout.stride).rounded(.up))
        let first = atEnd ? model.items.count - 3 : top + 1
        try await markRows(stage, first, first + 2)
        let offset = stage.offset
        let marked = stage.marks.selection
        let size = stage.window.frame.size
        try #require(size == PagedStage.size)

        for back in [false, true] {
            let session = try openTimeline(stage)
            try await settledLayout(stage)
            let content = try #require(stage.window.contentView)
            let anchor = try #require(descendant(TimelineWindowSize.Anchor.self, in: content))
            anchor.visible = { _ in NSRect(x: 0, y: 0, width: 1600, height: 1000) }
            #expect(stage.panel.handle(3))
            try await settledLayout(stage)
            #expect(session.player.expanded)
            #expect(stage.window.frame.size == TimelineWindowSize.expandedSize)
            if back { model.closeTimeline() } else { #expect(stage.panel.handle(53)) }
            #expect(model.timeline == nil)
            try await settledLayout(stage)
            #expect(stage.window.frame.size == size)
            #expect(stage.offset == offset)
            #expect(stage.marks.selection == marked)
        }
    }

    @Test(.timeLimit(.minutes(10)))
    func letterKeysUnderTheTimelineNeverReachTheHiddenSearchAndCommandWStillCloses() async throws {
        let stage = try await PagedStage(hosted: true)
        defer { stage.close() }
        let model = stage.model
        let panel = stage.panel
        try await stage.settle()
        try await markRows(stage, 1, 3)
        let marked = stage.marks.selection

        let window = SearchWindow(
            contentRect: NSRect(x: 0, y: 0, width: 40, height: 40),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let sink = KeySink(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        window.contentView = sink
        try #require(window.makeFirstResponder(sink))
        window.keys = { code, flags in panel.handle(code, flags) }
        func key(_ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(
                NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: flags,
                    timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil,
                    characters: characters,
                    charactersIgnoringModifiers: characters.lowercased(),
                    isARepeat: false,
                    keyCode: 13
                )
            )
        }

        let session = try openTimeline(stage)
        window.sendEvent(try key("w"))
        window.sendEvent(try key("W", .shift))
        #expect(sink.typed.isEmpty)
        #expect(model.timeline === session)
        #expect(model.request.query.isEmpty)
        #expect(stage.marks.selection == marked)
        #expect(panel.model === model)

        #expect(panel.handle(53))
        #expect(model.timeline == nil)
        window.sendEvent(try key("w"))
        window.sendEvent(try key("W", .shift))
        #expect(sink.typed == ["w", "W"])
        #expect(panel.model === model)
        #expect(stage.marks.selection == marked)

        _ = try openTimeline(stage)
        #expect(window.performKeyEquivalent(with: try key("w", .command)))
        #expect(panel.model == nil)
        #expect(model.timeline == nil)
    }
}
