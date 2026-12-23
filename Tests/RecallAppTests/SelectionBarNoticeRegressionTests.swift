import AppKit
import Foundation
import RecallKit
import Testing

@testable import RecallApp

@MainActor
private func markedOnlyRowFour() throws -> SearchSelectionModel {
    let model = SearchSelectionModel()
    model.sync(items: selectionItems(0..<8), scope: selectionScope)
    model.toggle(at: 4)
    try #require(markedRows(model) == [4])
    return model
}

@MainActor @Test func theBarSaysThatTheOnlyMarkedRowIsGone() throws {
    let model = try markedOnlyRowFour()
    var items = selectionItems(0..<8)
    items.remove(at: 4)
    model.sync(items: items, scope: selectionScope)

    #expect(model.selection.isEmpty)
    let notice = try #require(model.withdrawnNotice)
    #expect(SearchSelectionBar.isShown(model, notice: notice))

    model.pointerDown(row: 0, modifiers: [])
    #expect(model.phase == .pressed(row: 0))
    #expect(SearchSelectionBar.isShown(model, notice: notice))
}

@MainActor @Test func theBarSaysThatTheOnlyMarkedRowChanged() throws {
    let model = try markedOnlyRowFour()
    var items = selectionItems(0..<8)
    items[4] = selectionItem(4, text: "Edited after the search")
    model.sync(items: items, scope: selectionScope)

    #expect(model.selection.isEmpty)
    #expect(model.rejected == 1)
    #expect(SearchSelectionBar.isShown(model, notice: nil))

    model.pointerDown(row: 0, modifiers: [])
    #expect(model.phase == .pressed(row: 0))
    #expect(SearchSelectionBar.isShown(model, notice: nil))
}

@MainActor @Test func theResultListTellsTheModelHowTallItIs() {
    let marks = SearchSelectionModel()
    marks.sync(items: selectionItems(0..<20), scope: selectionScope)
    let scroll = SearchResultsScrollView(marks: marks)
    scroll.rows.update(query: "", cursor: 0, completed: selectionScope)

    scroll.frame = NSRect(x: 0, y: 0, width: 480, height: 490)
    scroll.tile()
    #expect(marks.viewportHeight == 490)

    scroll.frame = NSRect(x: 0, y: 0, width: 480, height: 300)
    scroll.tile()
    #expect(marks.viewportHeight == 300)
}
