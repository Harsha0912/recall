import AppKit
import Foundation
import RecallKit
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

    @Test(.timeLimit(.minutes(2)))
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

    @Test(.timeLimit(.minutes(2)), arguments: [false, true])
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
        try await markRows(stage, top + 1, top + 3)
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

    @Test(.timeLimit(.minutes(2)))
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
