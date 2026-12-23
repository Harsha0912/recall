import AppKit
import Foundation
import RecallKit
import Testing

@testable import RecallApp

extension SearchDragTests {
    private func handoff(_ stage: PagedStage) throws -> SearchSelectionHandoff {
        let access = stage.access
        return try #require(
            stage.marks.handoff(context: stage.search.context) { _ in access.allowed }
        )
    }

    private func openFromBar(_ stage: PagedStage) throws -> SearchSelectionHandoff {
        let selected = try handoff(stage)
        let open = try #require(stage.panel.actions(stage.model).viewTimeline)
        #expect(SearchSelectionBar.isShown(stage.marks, notice: nil))
        open(selected)
        return selected
    }

    private func laidOut(_ stage: PagedStage) async throws {
        try await stage.settle()
        stage.window.contentView?.layoutSubtreeIfNeeded()
    }

    private func load(_ stage: PagedStage, to count: Int) async throws {
        for _ in 0..<10 where stage.model.items.count < count && stage.model.hasMore {
            stage.scroll(to: stage.limit)
            try await stage.settle()
            try await stage.load()
        }
        try #require(stage.model.items.count >= count)
    }

    @Test(.timeLimit(.minutes(10)))
    func aRangeDraggedBackwardsDeepInHistoryOpensOnlyThatRangeAndBackRestoresIt() async throws {
        let stage = try await PagedStage(hosted: true)
        defer { stage.close() }
        let model = stage.model
        let panel = stage.panel
        try await stage.settle()
        try await load(stage, to: 120)
        stage.scroll(to: 97 * stage.rows.layout.stride)
        try await stage.settle()
        try await stage.load()
        try await laidOut(stage)
        try #require(stage.offset == 97 * stage.rows.layout.stride)
        try #require(stage.lastVisibleRow >= 101)

        let anchor = try #require(stage.marks.rows.ids[101])
        try stage.send(.leftMouseDown, at: stage.point(row: 101))
        try stage.send(.leftMouseDragged, at: stage.point(row: 100))
        try stage.send(.leftMouseDragged, at: stage.point(row: 98))
        try stage.send(.leftMouseUp, at: stage.point(row: 98))
        #expect(stage.marks.phase == .idle)
        #expect(markedRows(stage.marks) == Array(98...101))
        #expect(stage.marks.selection.anchor == anchor)
        #expect(stage.marks.lead == 98)
        #expect(model.detail == nil)
        try await laidOut(stage)
        #expect(markedRows(stage.marks) == Array(98...101))

        #expect(panel.handle(126, .shift))
        #expect(markedRows(stage.marks) == Array(97...101))
        #expect(panel.handle(126))
        #expect(panel.handle(126))
        #expect(model.selection == 95)
        #expect(panel.handle(36, .command))
        #expect(markedRows(stage.marks) == [95] + Array(97...101))
        try await laidOut(stage)
        let top = Int(stage.offset / stage.rows.layout.stride)
        try #require((top..<stage.lastVisibleRow).contains(98))
        try stage.send(.leftMouseDown, at: stage.point(row: 98), flags: .command)
        try stage.send(.leftMouseUp, at: stage.point(row: 98), flags: .command)
        let picked = [95, 97] + Array(99...101)
        #expect(markedRows(stage.marks) == picked)
        #expect(stage.marks.phase == .idle)
        #expect(model.detail == nil)
        try await laidOut(stage)

        let rows = model.items
        let offset = stage.offset
        let cursor = model.selection
        let marked = stage.marks.selection
        let expected = picked.map { rows[$0].rowKey }

        let selected = try openFromBar(stage)
        let session = try #require(model.timeline)
        #expect(selected.items.map(\.rowKey) == expected)
        #expect(session.items.map(\.rowKey) == expected)
        #expect(session.canAccess())
        try await laidOut(stage)
        #expect(stage.rows.window === stage.window)
        #expect(stage.offset == offset)
        #expect(model.pageDemand == nil)

        #expect(panel.handle(125, .shift))
        #expect(panel.handle(126, .shift))
        #expect(panel.handle(36, .command))
        #expect(panel.handle(125))
        stage.advance(1)
        #expect(stage.marks.selection == marked)
        #expect(model.selection == cursor)
        #expect(model.detail == nil)
        #expect(model.timeline === session)

        #expect(panel.handle(53))
        #expect(model.timeline == nil)
        #expect(panel.model === model)
        try await laidOut(stage)
        #expect(model.items.map(\.rowKey) == rows.map(\.rowKey))
        #expect(stage.marks.selection == marked)
        #expect(markedRows(stage.marks) == picked)
        #expect(model.selection == cursor)
        #expect(stage.offset == offset)
        #expect(try handoff(stage).items.map(\.rowKey) == expected)

        let focus = model.focus
        _ = try openFromBar(stage)
        let again = try #require(model.timeline)
        #expect(again !== session)
        #expect(again.items.map(\.rowKey) == expected)
        model.closeTimeline()
        #expect(model.timeline == nil)
        #expect(model.focus == focus + 1)
        try await laidOut(stage)
        #expect(stage.marks.selection == marked)
        #expect(stage.offset == offset)
        #expect(model.selection == cursor)

        #expect(panel.handle(53))
        #expect(markedRows(stage.marks).isEmpty)
        #expect(!selected.canAccess())
        #expect(!SearchSelectionBar.isShown(stage.marks, notice: nil))
        #expect(panel.model === model)
    }

    @Test(.timeLimit(.minutes(10)))
    func aRangeHeldAtTheEdgeAcrossEveryPageOpensExactlyThoseRows() async throws {
        let stage = try await PagedStage(hosted: true)
        defer { stage.close() }
        let model = stage.model
        try await stage.settle()
        try stage.send(.leftMouseDown, at: stage.point(row: 2))
        try stage.send(.leftMouseDragged, at: stage.point(row: 4))
        try stage.send(.leftMouseDragged, at: stage.below(300))
        var pages = 0
        for _ in 0..<20 where model.hasMore {
            stage.advance(2)
            try await stage.load()
            pages += 1
        }
        #expect(!model.hasMore)
        #expect(pages >= 4)
        stage.advance(4)
        let total = model.items.count
        #expect(total > 160)
        try stage.send(.leftMouseUp, at: stage.below(300))
        #expect(stage.marks.phase == .idle)
        #expect(!stage.rows.isAutoscrolling)
        #expect(markedRows(stage.marks) == Array(2..<total))
        try await laidOut(stage)
        #expect(stage.lastVisibleRow == total - 1)
        #expect(stage.offset <= stage.limit)

        let offset = stage.offset
        let marked = stage.marks.selection
        let expected = model.items[2..<total].map(\.rowKey)
        let selected = try openFromBar(stage)
        let session = try #require(model.timeline)
        #expect(session.items.map(\.rowKey) == expected)
        #expect(Set(session.items.map(\.rowKey)).count == expected.count)
        #expect(!session.items.contains { $0.rowKey == model.items[0].rowKey })
        #expect(!session.items.contains { $0.rowKey == model.items[1].rowKey })
        stage.advance(2)
        try await laidOut(stage)
        #expect(stage.offset == offset)
        #expect(model.pageDemand == nil)
        #expect(model.items.count == total)

        #expect(stage.panel.handle(53))
        #expect(model.timeline == nil)
        try await laidOut(stage)
        #expect(stage.offset == offset)
        #expect(stage.marks.selection == marked)
        #expect(selected.canAccess())

        stage.access.allowed = false
        #expect(!selected.canAccess())
        stage.access.allowed = true
        model.request.query = "forecast"
        await model.refresh(model.request, using: stage.search)
        #expect(markedRows(stage.marks).isEmpty)
        #expect(stage.marks.rejected == 0)
        #expect(!selected.canAccess())
        #expect(!SearchSelectionBar.isShown(stage.marks, notice: nil))
        #expect(model.timeline == nil)
    }
}

@MainActor
@Test(.timeLimit(.minutes(10)))
func aKeyboardRangeAroundAGapPlaysOnlyItsSpeechAndStopsOnANewSearch() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(0, seconds: 8)
    _ = try fixture.speech(0, length: 2, segment: tape, text: "Opening words")
    _ = try fixture.speech(2, length: 4, segment: tape, text: "Unselected words")
    _ = try fixture.speech(6, length: 2, segment: tape, text: "Closing words")
    let panel = SearchPanelController()
    var state = MenuState()
    state.isDatabaseOpen = true
    let search = fixture.panel.search
    let model = try #require(panel.prepare(search: search, state: state))
    await model.refresh(model.request, using: search)

    func row(_ text: String) throws -> Int {
        try #require(
            model.items.firstIndex {
                if case .audio(let record) = $0.source { record.text == text } else { false }
            }
        )
    }
    let opening = try row("Opening words")
    let closing = try row("Closing words")
    let between = try row("Unselected words")
    try #require(Set([opening, closing, between]).count == 3)

    model.selection = closing
    #expect(panel.handle(36, .command))
    for _ in 0..<abs(opening - closing) { #expect(panel.handle(opening > closing ? 125 : 126)) }
    #expect(model.selection == opening)
    #expect(panel.handle(36, .command))
    #expect(markedRows(model.marks) == [opening, closing].sorted())

    let selected = try #require(model.marks.handoff(context: fixture.context) { _ in true })
    let open = try #require(panel.actions(model).viewTimeline)
    open(selected)
    let opened = try #require(model.timeline)
    #expect(
        Set(opened.items.map(\.rowKey))
            == Set([model.items[opening], model.items[closing]].map(\.rowKey))
    )

    let sounds = SilentSounds()
    let script = TickScript()
    model.showTimeline(selected.items, canAccess: selected.canAccess, player: script.player(sounds))
    let session = try #require(model.timeline)
    #expect(session !== opened)
    let player = session.player
    await player.load(items: session.items, context: fixture.context) {
        model.timeline === session && session.canAccess()
    }
    player.consentToSound()
    #expect(player.evidence?.lines.map(\.text) == ["Opening words", "Closing words"])
    #expect(player.evidence?.unavailable.isEmpty == true)

    #expect(panel.handle(49))
    #expect(player.playing)
    await player.finished()
    #expect(!player.playing)
    #expect(sounds.sounding.isEmpty)
    #expect(sounds.clips.count == 2)
    #expect(sounds.clips.allSatisfy { $0.count == 2 * TimelineFixture.rate })
    let heard = script.times.map { $0.timeIntervalSince(fixture.start) }
    #expect(heard.contains { $0 < 2 })
    #expect(heard.contains { $0 >= 6 })
    #expect(heard.allSatisfy { (0...2).contains($0) || (6...8).contains($0) })

    #expect(panel.handle(49))
    #expect(player.playing)
    model.request.query = "Closing"
    await model.refresh(model.request, using: search)
    #expect(markedRows(model.marks).isEmpty)
    #expect(!selected.canAccess())
    await player.finished()
    #expect(!player.playing)
    #expect(sounds.sounding.isEmpty)
    #expect(!player.canShow)
    let ticks = script.count
    #expect(panel.handle(49))
    await player.finished()
    #expect(!player.playing)
    #expect(script.count == ticks)

    #expect(panel.handle(53))
    #expect(model.timeline == nil)
    #expect(panel.model === model)
}
