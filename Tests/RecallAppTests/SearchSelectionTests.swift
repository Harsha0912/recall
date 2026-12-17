import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

let selectionScope = SearchRequest(query: "", limit: 40)

func selectionItem(_ index: Int, text: String? = nil) -> SearchItem {
    let time = Date(timeIntervalSince1970: 1_700_000_000 - Double(index) * 30 + 0.125)
    if index % 5 == 4 {
        let record = TranscriptRecord(
            id: Int64(index),
            stream: .system,
            startedAt: time,
            endedAt: time.addingTimeInterval(4.5),
            speaker: "Speaker \(index % 3)",
            text: text ?? "Spoken note \(index)"
        )
        return SearchItem(source: .audio(record), snippet: record.text, score: 0, foundBy: [])
    }
    let moment = Moment(
        id: UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index)) ?? UUID(),
        timestamp: time,
        appName: "Notes",
        bundleID: "",
        windowTitle: "Draft \(index)",
        text: text ?? "Screen note \(index)",
        source: .accessibility
    )
    return SearchItem(source: .screen(moment), snippet: moment.text, score: 0, foundBy: [])
}

func selectionItems(_ range: Range<Int>) -> [SearchItem] {
    range.map { selectionItem($0) }
}

@MainActor func markedRows(_ model: SearchSelectionModel) -> [Int] {
    model.rows.ids.indices.filter { model.isMarked($0) }
}

@MainActor
final class SelectionProbe {
    var allowed = true
    var reached: [Int] = []
}

@MainActor private func selectionModel(_ count: Int) -> SearchSelectionModel {
    let model = SearchSelectionModel()
    model.sync(items: selectionItems(0..<count), scope: selectionScope)
    return model
}

@MainActor @Test func anchoredRangeFollowsTheMovingEndInBothDirections() {
    let model = selectionModel(12)
    model.pointerDown(row: 6, modifiers: [])
    #expect(model.phase == .pressed(row: 6))
    model.pointerMoved(row: 6, exceeded: false)
    model.pointerMoved(row: 7, exceeded: false)
    #expect(markedRows(model).isEmpty)
    #expect(model.phase == .pressed(row: 6))
    model.pointerMoved(row: 9, exceeded: true)
    #expect(markedRows(model) == Array(6...9))
    #expect(model.isDragging)
    model.pointerMoved(row: 2, exceeded: true)
    #expect(markedRows(model) == Array(2...6))
    #expect(model.pointerUp(row: nil) == .none)
    #expect(model.phase == .idle)
    #expect(markedRows(model) == Array(2...6))
    #expect(model.selection.anchor == model.rows.ids[6])
}

@MainActor @Test func commandAndShiftBuildGappedSelections() {
    let model = selectionModel(12)
    model.pointerDown(row: 1, modifiers: .command)
    #expect(model.pointerUp(row: 1) == .none)
    model.pointerDown(row: 4, modifiers: .command)
    _ = model.pointerUp(row: 4)
    #expect(markedRows(model) == [1, 4])
    model.pointerDown(row: 6, modifiers: .shift)
    _ = model.pointerUp(row: 6)
    #expect(markedRows(model) == [1, 4, 5, 6])
    #expect(model.summary == SearchSelection.Summary(count: 4, runs: 2, skipped: 2))
    #expect(SearchSelectionBar.title(model.summary) == "4 selected · 1 gap")
    #expect(
        SearchSelectionBar.detail(model.summary)
            == "4 moments selected in 2 groups, skipping 2 rows between them"
    )
    model.pointerDown(row: 3, modifiers: .shift)
    _ = model.pointerUp(row: 3)
    #expect(markedRows(model) == [1, 3, 4])
    model.pointerDown(row: 3, modifiers: .command)
    model.pointerMoved(row: 4, exceeded: true)
    _ = model.pointerUp(row: 4)
    #expect(markedRows(model) == [1])
    #expect(SearchSelectionBar.title(model.summary) == "1 selected")
}

@MainActor @Test func shiftWithoutAnAnchorStartsAtTheCursor() {
    let model = selectionModel(12)
    model.pointerDown(row: 7, modifiers: .shift, cursor: 3)
    _ = model.pointerUp(row: 7)
    #expect(markedRows(model) == Array(3...7))
    model.clear()
    model.extend(from: 5, to: 4)
    model.extend(from: 4, to: 3)
    #expect(markedRows(model) == [3, 4, 5])
    model.extend(from: 3, to: 6)
    #expect(markedRows(model) == [5, 6])
}

@MainActor @Test func selectionSurvivesAppendedRowsAndRejectsChangedContent() {
    let model = selectionModel(10)
    var items = model.rows.items
    model.pointerDown(row: 2, modifiers: [])
    model.pointerMoved(row: 4, exceeded: true)
    _ = model.pointerUp(row: 4)
    let anchor = model.selection.anchor
    items += selectionItems(10..<25)
    model.sync(items: items, scope: selectionScope)
    #expect(markedRows(model) == [2, 3, 4])
    #expect(model.selection.anchor == anchor)
    #expect(model.rejected == 0)
    items[3].similar += 2
    items[3].snippet = "Regrouped"
    model.sync(items: items, scope: selectionScope)
    #expect(markedRows(model) == [2, 3, 4])
    items[3] = selectionItem(3, text: "Edited after the search")
    model.sync(items: items, scope: selectionScope)
    #expect(markedRows(model) == [2, 4])
    #expect(model.rejected == 1)
    #expect(
        SearchSelectionBar.notice(rejected: model.rejected)
            == "1 moment changed and was deselected"
    )
    #expect(model.summary == SearchSelection.Summary(count: 2, runs: 2, skipped: 1))
    items.remove(at: 4)
    model.sync(items: items, scope: selectionScope)
    #expect(markedRows(model) == [2])
    #expect(model.rejected == 1)
    model.pointerDown(row: 20, modifiers: .shift)
    _ = model.pointerUp(row: 20)
    #expect(markedRows(model) == Array(2...20))
    #expect(model.rejected == 0)
}

@MainActor @Test func aNewSearchClearsTheSelectionButALargerLimitKeepsIt() {
    let model = selectionModel(10)
    model.toggle(at: 2)
    model.toggle(at: 5)
    var wider = selectionScope
    wider.limit = 80
    model.sync(items: model.rows.items, scope: wider)
    #expect(markedRows(model) == [2, 5])
    model.pointerDown(row: 6, modifiers: [])
    model.pointerMoved(row: 8, exceeded: true)
    var other = selectionScope
    other.query = "plan"
    model.sync(items: model.rows.items, scope: other)
    #expect(markedRows(model).isEmpty)
    #expect(model.phase == .idle)
    #expect(model.selection.anchor == nil)
    #expect(model.pointerUp(row: 8) == .none)
}

@MainActor @Test func rowsWithoutAStoredIdentityAreNeverMarked() {
    let model = SearchSelectionModel()
    var items = selectionItems(0..<4)
    let unsaved = TranscriptRecord(
        stream: .mic,
        startedAt: Date(timeIntervalSince1970: 1_700_000_100),
        endedAt: Date(timeIntervalSince1970: 1_700_000_104),
        text: "Not stored yet"
    )
    items[1] = SearchItem(source: .audio(unsaved), snippet: "", score: 0, foundBy: [])
    model.sync(items: items, scope: selectionScope)
    model.pointerDown(row: 0, modifiers: [])
    model.pointerMoved(row: 2, exceeded: true)
    _ = model.pointerUp(row: 2)
    #expect(markedRows(model) == [0, 2])
    model.toggle(at: 1)
    #expect(markedRows(model) == [0, 2])
    #expect(model.selection.items(in: model.rows) == [items[0], items[2]])
    model.pointerDown(row: 1, modifiers: .command)
    #expect(model.phase == .idle)
    model.pointerDown(row: 1, modifiers: [])
    model.pointerMoved(row: 3, exceeded: true)
    #expect(model.pointerUp(row: 3) == .none)
    #expect(markedRows(model).isEmpty)
    model.pointerDown(row: 3, modifiers: [])
    model.pointerMoved(row: 1, exceeded: true)
    _ = model.pointerUp(row: 1)
    #expect(markedRows(model) == [2, 3])
    #expect(model.lead == 2)
    model.clear()
    model.extend(from: 0, to: 1)
    #expect(markedRows(model) == [0])
    #expect(model.lead == nil)
    model.extend(from: 1, to: 2)
    #expect(markedRows(model) == [0, 2])
    #expect(model.lead == 2)
}

@MainActor @Test func aClickOpensOneRowAndStaleReleasesDoNothing() {
    let model = selectionModel(8)
    model.pointerDown(row: 3, modifiers: [])
    #expect(model.pointerUp(row: 3) == .open(3))
    #expect(markedRows(model).isEmpty)
    #expect(model.pointerUp(row: 3) == .none)
    model.pointerDown(row: 3, modifiers: [])
    #expect(model.pointerUp(row: 4) == .none)
    model.pointerDown(row: 3, modifiers: [])
    #expect(model.pointerUp(row: nil) == .none)
    model.toggle(at: 5)
    model.pointerDown(row: 1, modifiers: [])
    model.pointerMoved(row: 2, exceeded: true)
    model.cancelPointer(restoring: false)
    #expect(markedRows(model) == [1, 2])
    model.pointerMoved(row: 6, exceeded: true)
    #expect(model.pointerUp(row: 1) == .none)
    #expect(markedRows(model) == [1, 2])
    model.toggle(at: 4)
    model.pointerDown(row: nil, modifiers: [])
    model.pointerMoved(row: 7, exceeded: false)
    #expect(markedRows(model) == [1, 2, 4])
    #expect(model.pointerUp(row: nil) == .none)
    #expect(markedRows(model).isEmpty)
    #expect(!SearchSelectionBar.isShown(model, notice: nil))
    model.pointerDown(row: 2, modifiers: .command)
    #expect(!SearchSelectionBar.isShown(model, notice: nil))
    _ = model.pointerUp(row: 2)
    #expect(SearchSelectionBar.isShown(model, notice: nil))
    model.pointerDown(row: 3, modifiers: .command)
    #expect(SearchSelectionBar.isShown(model, notice: nil))
    _ = model.pointerUp(row: 3)
    model.pointerDown(row: 5, modifiers: [])
    #expect(SearchSelectionBar.isShown(model, notice: nil))
    #expect(model.pointerUp(row: 5) == .open(5))
    #expect(markedRows(model) == [2, 3])
}

@MainActor @Test func escapeUnwindsADragThenTheSelection() {
    let model = selectionModel(12)
    #expect(!model.escape())
    model.toggle(at: 2)
    model.pointerDown(row: 5, modifiers: [])
    model.pointerMoved(row: 8, exceeded: true)
    #expect(markedRows(model) == Array(5...8))
    #expect(model.escape())
    #expect(model.phase == .idle)
    #expect(markedRows(model) == [2])
    model.pointerMoved(row: 9, exceeded: true)
    #expect(model.pointerUp(row: 9) == .none)
    #expect(markedRows(model) == [2])
    #expect(model.escape())
    #expect(markedRows(model).isEmpty)
    #expect(!model.escape())
}

@MainActor @Test func keyboardExtendsTogglesAndClearsBeforeClosing() throws {
    let panel = SearchPanelController()
    let model = try #require(panel.prepare(search: nil, state: MenuState()))
    #expect(!panel.handle(125, .shift))
    model.accept(SearchResponse(items: selectionItems(0..<6), mode: .keyword), for: model.request)
    #expect(panel.handle(125, .shift))
    #expect(panel.handle(125, .shift))
    #expect(markedRows(model.marks) == [0, 1, 2])
    #expect(model.selection == 2)
    #expect(panel.handle(126, .shift))
    #expect(markedRows(model.marks) == [0, 1])
    #expect(panel.handle(125))
    #expect(panel.handle(125))
    #expect(model.selection == 3)
    #expect(markedRows(model.marks) == [0, 1])
    #expect(panel.handle(36, .command))
    #expect(markedRows(model.marks) == [0, 1, 3])
    #expect(!panel.handle(36, [.command, .shift]))
    #expect(panel.handle(36))
    #expect(model.detail == model.items[3])
    #expect(markedRows(model.marks) == [0, 1, 3])
    #expect(panel.handle(53))
    #expect(model.detail == nil)
    #expect(panel.handle(53))
    #expect(markedRows(model.marks).isEmpty)
    #expect(panel.model === model)
    model.marks.toggle(at: 1)
    model.request.query = "next"
    #expect(!panel.handle(125, .shift))
    #expect(!panel.handle(36, .command))
    model.accept(SearchResponse(items: selectionItems(0..<6), mode: .keyword), for: model.request)
    #expect(markedRows(model.marks).isEmpty)
    #expect(panel.handle(53))
    #expect(panel.model == nil)
}

@MainActor @Test func shiftArrowContinuesFromTheMovingEndAndKeepsTheAnchor() throws {
    let panel = SearchPanelController()
    let model = try #require(panel.prepare(search: nil, state: MenuState()))
    model.accept(SearchResponse(items: selectionItems(0..<30), mode: .keyword), for: model.request)
    let marks = model.marks
    marks.pointerDown(row: 5, modifiers: [])
    marks.pointerMoved(row: 12, exceeded: true)
    _ = marks.pointerUp(row: nil)
    #expect(marks.lead == 12)
    #expect(model.selection == 0)
    #expect(panel.handle(125, .shift))
    #expect(markedRows(marks) == Array(5...13))
    #expect(model.selection == 13)
    #expect(marks.selection.anchor == marks.rows.ids[5])
    #expect(panel.handle(126, .shift))
    #expect(panel.handle(126, .shift))
    #expect(markedRows(marks) == Array(5...11))
    #expect(model.selection == 11)

    marks.pointerDown(row: 20, modifiers: [])
    marks.pointerMoved(row: 9, exceeded: true)
    _ = marks.pointerUp(row: nil)
    #expect(marks.lead == 9)
    #expect(panel.handle(126, .shift))
    #expect(markedRows(marks) == Array(8...20))
    #expect(model.selection == 8)
    #expect(panel.handle(125, .shift))
    #expect(panel.handle(125, .shift))
    #expect(markedRows(marks) == Array(10...20))
    #expect(marks.selection.anchor == marks.rows.ids[20])

    marks.pointerDown(row: 2, modifiers: [])
    marks.pointerMoved(row: 4, exceeded: true)
    #expect(marks.escape())
    #expect(marks.lead == 10)
    #expect(panel.handle(126, .shift))
    #expect(markedRows(marks) == Array(9...20))

    marks.pointerDown(row: 22, modifiers: [])
    marks.pointerMoved(row: 25, exceeded: true)
    marks.cancelPointer(restoring: false)
    #expect(panel.handle(125, .shift))
    #expect(markedRows(marks) == Array(22...26))

    model.accept(SearchResponse(items: selectionItems(0..<40), mode: .keyword), for: model.request)
    #expect(model.selection == 0)
    #expect(marks.lead == 26)
    #expect(panel.handle(125, .shift))
    #expect(markedRows(marks) == Array(22...27))
    #expect(model.selection == 27)
    #expect(marks.selection.anchor == marks.rows.ids[22])

    marks.pointerDown(row: 3, modifiers: .command)
    _ = marks.pointerUp(row: 3)
    #expect(panel.handle(125, .shift))
    #expect(markedRows(marks) == [3, 4] + Array(22...27))
    #expect(model.selection == 4)

    #expect(panel.handle(125))
    #expect(panel.handle(125))
    #expect(panel.handle(125))
    #expect(marks.lead == nil)
    #expect(marks.selection.anchor == nil)
    #expect(panel.handle(125, .shift))
    #expect(markedRows(marks) == [3, 4, 7, 8] + Array(22...27))
    #expect(panel.handle(126, .shift))
    #expect(panel.handle(126, .shift))
    #expect(markedRows(marks) == [3, 4, 6, 7] + Array(22...27))
    #expect(model.selection == 6)

    for _ in 0..<50 { #expect(panel.handle(125, .shift)) }
    #expect(model.selection == 39)
    #expect(marks.lead == 39)
    #expect(markedRows(marks) == [3, 4] + Array(7...39))

    marks.pointerDown(row: 10, modifiers: [])
    marks.pointerMoved(row: 12, exceeded: true)
    #expect(panel.handle(126))
    #expect(panel.handle(126, .shift))
    #expect(panel.handle(36))
    #expect(panel.handle(36, .command))
    #expect(model.detail == nil)
    #expect(model.selection == 39)
    #expect(markedRows(marks) == [10, 11, 12])
    _ = marks.pointerUp(row: nil)
}

@MainActor @Test func handoffIsInListOrderAndGoesStaleWithTheSelection() throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let model = selectionModel(10)
    let probe = SelectionProbe()
    model.toggle(at: 6)
    model.toggle(at: 1)
    model.toggle(at: 4)
    let found = model.handoff(context: context, canAccess: { _ in probe.allowed })
    let handoff = try #require(found)
    let items = model.rows.items
    #expect(handoff.items == [items[1], items[4], items[6]])
    #expect(handoff.canAccess())
    probe.allowed = false
    #expect(!handoff.canAccess())
    probe.allowed = true
    model.toggle(at: 7)
    #expect(!handoff.canAccess())
    model.toggle(at: 7)
    #expect(handoff.canAccess())
    model.pointerDown(row: 0, modifiers: .command)
    let midDrag = model.handoff(context: context, canAccess: { _ in true })
    #expect(midDrag == nil)
    #expect(!handoff.canAccess())
    #expect(model.escape())
    #expect(handoff.canAccess())
    model.clear()
    let empty = model.handoff(context: context, canAccess: { _ in true })
    #expect(empty == nil)
}

@MainActor @Test func panelActionsComeFromTheControllerHook() throws {
    let panel = SearchPanelController()
    let probe = SelectionProbe()
    panel.actions = { _ in
        var actions = SearchSelectionActions()
        actions.reachedRow = { probe.reached.append($0) }
        return actions
    }
    let model = try #require(panel.prepare(search: nil, state: MenuState()))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
        styleMask: [.borderless],
        backing: .buffered,
        defer: true
    )
    window.isReleasedWhenClosed = false
    let allow: @MainActor (CaptureContext) -> Bool = { _ in true }
    let actions = panel.content(model, in: window, canAccess: allow).actions
    actions.reachedRow(7)
    #expect(probe.reached == [7])
    #expect(actions.viewTimeline == nil && actions.delete == nil && actions.copyContext == nil)
}

@MainActor @Test func escapeClosesThePanelWhileANewSearchHidesTheSelection() throws {
    let panel = SearchPanelController()
    let model = try #require(panel.prepare(search: nil, state: MenuState()))
    model.accept(SearchResponse(items: selectionItems(0..<6), mode: .keyword), for: model.request)
    model.marks.toggle(at: 1)
    model.request.query = "next"
    #expect(model.loading)
    #expect(panel.handle(53))
    #expect(panel.model == nil)
    #expect(markedRows(model.marks) == [1])
}

@MainActor @Test func searchWindowPassesModifiedKeysWithTheirFlags() throws {
    let window = SearchWindow(
        contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
        styleMask: [.borderless],
        backing: .buffered,
        defer: true
    )
    window.isReleasedWhenClosed = false
    var codes: [UInt16] = []
    var modifiers: [NSEvent.ModifierFlags] = []
    window.keys = { code, flags in
        codes.append(code)
        modifiers.append(flags)
        return true
    }
    let sent: [(UInt16, NSEvent.ModifierFlags, Bool)] = [
        (125, [.shift, .numericPad, .function], false), (36, .command, false), (53, [], false),
        (36, [], true), (76, [], true), (13, .command, false),
    ]
    for (code, flags, repeated) in sent {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: repeated,
                keyCode: code
            )
        )
        window.sendEvent(event)
    }
    #expect(codes == [125, 36, 53, 13])
    #expect(modifiers == [.shift, .command, [], .command])
}

@MainActor @Test func panelItemsReachTheSelectionWheneverTheyChange() {
    let model = SearchPanelModel()
    let first = SearchResponse(items: selectionItems(0..<5), mode: .keyword)
    model.accept(first, for: model.request)
    #expect(model.marks.rows.items == first.items)
    model.marks.toggle(at: 4)
    var changed = first
    changed.items[4] = selectionItem(4, text: "Corrected transcript")
    model.accept(changed, for: model.request)
    #expect(model.marks.rows.items == changed.items)
    #expect(markedRows(model.marks).isEmpty)
    #expect(model.marks.rejected == 1)
}
