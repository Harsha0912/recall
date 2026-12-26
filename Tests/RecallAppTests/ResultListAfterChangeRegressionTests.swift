import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp
@testable import RecallAudio

@MainActor
private struct SpokenList {
    let fixture: PanelSearchFixture
    let model = SearchPanelModel()
    let board = NSPasteboard.withUniqueName()

    init(_ lines: [String]) async throws {
        fixture = try PanelSearchFixture()
        for (index, text) in lines.enumerated() {
            let start = fixture.start.addingTimeInterval(Double(index) * 20)
            try fixture.context.database.transcripts.insert(
                TranscriptRecord(
                    stream: .mic,
                    startedAt: start,
                    endedAt: start.addingTimeInterval(4),
                    text: text
                )
            )
        }
        var state = MenuState()
        state.isDatabaseOpen = true
        model.access = { true }
        model.longestHeldAnswer = .seconds(3_600)
        model.clipboard = { [board] in board }
        model.update(state, search: fixture.search)
        await model.refresh(model.request, using: fixture.search)
    }

    func clean() {
        board.releaseGlobally()
        fixture.clean()
    }
}

private func listedPage(_ name: String, _ offset: TimeInterval) -> SearchItem {
    SearchItem(
        source: .screen(
            Moment(
                timestamp: Date(timeIntervalSince1970: 1_700_000_000 + offset),
                appName: name,
                bundleID: "test.\(name)",
                windowTitle: "Plan",
                text: "Text of \(name)",
                source: .accessibility
            )
        ),
        snippet: name,
        score: 1,
        foundBy: [.keyword]
    )
}

@MainActor
@Test func aKeyWaitsWhenTheRowUnderItWasDeleted() async throws {
    let list = try await SpokenList(["Cedar talk", "Garden talk", "Violet talk"])
    defer { list.clean() }
    let model = list.model
    var now: TimeInterval = 100
    model.clock = { now }
    try #require(model.items.count == 3)
    model.move(1)
    try #require(model.items[model.selection].text == "Garden talk")
    try list.fixture.context.database.transcripts.delete(
        from: list.fixture.start.addingTimeInterval(19),
        to: list.fixture.start.addingTimeInterval(25)
    )

    await model.dropGoneRows(using: list.fixture.search)
    #expect(model.items.map(\.text) == ["Violet talk", "Cedar talk"])
    model.open()
    model.openTimeline()

    #expect(model.detail == nil && model.timeline == nil)
    #expect(!model.copyText())
    #expect(list.board.string(forType: .string) == nil)
    now += SearchPanelModel.selectionGrace
    #expect(model.copyText())
    #expect(list.board.string(forType: .string) == "Cedar talk")
}

@MainActor
@Test func nothingInTheListIsCopiedUnderATimeline() async throws {
    let list = try await SpokenList(["Cedar talk"])
    defer { list.clean() }
    let model = list.model
    #expect(model.copyText())
    #expect(list.board.string(forType: .string) == "Cedar talk")
    list.board.clearContents()

    model.showTimeline(model.items, player: TimelinePlayerModel(gate: PreviewAudioGate()))
    #expect(!model.copyText())
    #expect(list.board.string(forType: .string) == nil)

    model.closeTimeline()
    #expect(model.copyText())
}

@MainActor
@Test func aRightClickChoiceStaysWithTheRowItWasMadeOn() {
    let clicked = listedPage("Clicked", 20)
    let scope = SearchRequest(query: "")
    let marks = SearchSelectionModel()
    marks.sync(items: [clicked], scope: scope)
    let list = SearchRowsView(marks: marks)
    defer { withExtendedLifetime(list) {} }
    var shown: [Int] = []
    var copied: [Int] = []
    list.commands = SearchRowCommands(
        showInTimeline: { shown.append($0) },
        copy: { copied.append($0) }
    )
    let menu = list.menu(forRow: 0)
    func choose(_ title: String) {
        let item = menu.item(withTitle: title)
        _ = item?.target?.perform(item?.action, with: item)
    }

    marks.sync(items: [listedPage("Newer", 30), clicked], scope: scope)
    choose("Show in Timeline")
    choose("Copy Text")
    #expect(shown == [1] && copied == [1])

    marks.sync(items: [listedPage("Newer", 30)], scope: scope)
    choose("Show in Timeline")
    choose("Copy Text")
    #expect(shown == [1] && copied == [1])
}
