import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

private func row(_ name: String, _ offset: TimeInterval, text: String? = nil) -> SearchItem {
    SearchItem(
        source: .screen(
            Moment(
                timestamp: Date(timeIntervalSince1970: 1_700_000_000 + offset),
                appName: name,
                bundleID: "test.\(name)",
                windowTitle: "Plan",
                text: text ?? "Text of \(name)",
                source: .accessibility
            )
        ),
        snippet: name,
        score: 1,
        foundBy: [.keyword]
    )
}

@MainActor
private func board() -> NSPasteboard {
    NSPasteboard(name: NSPasteboard.Name("recall-flow-\(UUID().uuidString)"))
}

@MainActor
private func searched(_ rows: [SearchItem]) -> SearchPanelModel {
    let model = SearchPanelModel()
    model.request.query = "plan"
    model.accept(SearchResponse(items: rows, mode: .keyword), for: model.request)
    return model
}

@MainActor
struct SearchFlowTests {
    let rows = [row("Third", 30), row("Second", 20), row("First", 10)]

    @Test func copyTakesTheSelectedResultWithoutOpeningIt() {
        let model = searched(rows)
        let board = board()
        defer { board.releaseGlobally() }
        model.move(1)
        #expect(model.copyText(to: board))
        #expect(board.string(forType: .string) == "Text of Second")
        #expect(model.copied == "Copied text" && model.detail == nil)
        model.marks.toggle(at: 0)
        model.marks.toggle(at: 2)
        #expect(model.copyText(to: board))
        #expect(board.string(forType: .string) == "Text of First\n\nText of Third")
        #expect(model.copyText(at: 1, to: board))
        #expect(board.string(forType: .string) == "Text of Second")
    }

    @Test func copyLeavesTheClipboardAloneWithoutAccessTextOrResults() {
        let model = searched([row("Empty", 0, text: "")])
        let board = board()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("mine", forType: .string)
        #expect(!model.copyText(to: board))
        #expect(model.copied == "No text to copy")
        model.request.query = "next"
        #expect(!model.copyText(to: board))
        let locked = searched(rows)
        locked.access = { false }
        #expect(!locked.copyText(to: board))
        #expect(locked.copied == nil)
        #expect(board.string(forType: .string) == "mine")
    }

    @Test func downAndReturnPressedWhileSearchingOpenTheRowYouMeant() {
        let model = searched(rows)
        model.request.query = "plan b"
        model.move(1)
        model.move(1)
        model.move(-1)
        model.open()
        #expect(model.detail == nil)
        model.accept(SearchResponse(items: rows, mode: .keyword), for: model.request)
        #expect(model.selection == 1 && model.detail == rows[1])
    }

    @Test func aNewSearchForgetsKeysPressedForTheOldOne() {
        let model = searched(rows)
        model.request.query = "plan b"
        model.move(2)
        model.openTimeline()
        model.request.query = "plan bc"
        model.accept(SearchResponse(items: rows, mode: .keyword), for: model.request)
        #expect(model.selection == 0 && model.detail == nil && model.timeline == nil)
    }

    @Test func aLateAnswerNeverReplacesTheCurrentSearch() {
        let model = searched(rows)
        let old = model.request
        model.request.query = "plan b"
        model.accept(SearchResponse(items: [rows[2]], mode: .keyword), for: old)
        #expect(model.items == rows && model.loading)
    }

    @Test func theTimelineOpensFromAResultOrItsMomentAndReturnsThere() {
        let model = searched(rows)
        model.move(1)
        model.openTimeline()
        #expect(model.timeline?.player.around == rows[1] && model.detail == nil)
        model.closeTimeline()
        #expect(model.detail == nil && model.selection == 1)
        model.open()
        model.openTimeline()
        #expect(model.timeline?.player.around == rows[1])
        model.closeTimeline()
        #expect(model.detail == rows[1])
    }

    @Test func arrowsStepThroughOpenedResults() {
        let model = searched(rows)
        model.open()
        #expect(model.canStep(1) && !model.canStep(-1))
        model.step(1)
        #expect(model.detail == rows[1] && model.selection == 1)
        model.step(1)
        model.step(1)
        #expect(model.detail == rows[2] && !model.canStep(1))
        model.step(-1)
        #expect(model.detail == rows[1])
    }

    @Test func aFailedSearchCanBeTriedAgainWithoutRetyping() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let model = SearchPanelModel()
        model.request.query = "plan"
        model.request.mode = .meaning
        let attempt = model.attempt
        model.retry()
        #expect(model.attempt == attempt)
        await model.refresh(model.request, using: fixture.search)
        try #require(model.error != nil)
        model.retry()
        #expect(model.error == nil && model.loading && model.attempt == attempt + 1)
        #expect(model.request.query == "plan")
    }

    @Test func typingAfterAFailedSearchClearsTheOldError() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let model = SearchPanelModel()
        model.request.query = "plan"
        model.request.mode = .meaning
        await model.refresh(model.request, using: fixture.search)
        try #require(model.error != nil)
        model.request.query = "plan b"
        #expect(model.error == nil && model.loading)
    }

    @Test func aWeakMatchSaysSoAboveTheList() {
        let model = SearchPanelModel()
        model.request.query = "plna"
        model.accept(
            SearchResponse(items: rows, mode: .hybrid, note: SearchService.weakMatchNote),
            for: model.request
        )
        #expect(model.listTitle.hasPrefix("No close match"))
        #expect(!model.listTitle.contains("Top matches"))
        model.request.app = "Mail"
        model.period = .today
        #expect(model.activeFilters == ["Today", "Mail"])
    }
}

@MainActor
struct SearchLatePressTests {
    private func press(_ window: SearchWindow, _ type: NSEvent.EventType, clicks: Int) throws
        -> NSEvent
    {
        try #require(
            NSEvent.mouseEvent(
                with: type,
                location: NSPoint(x: 20, y: 20),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: clicks,
                pressure: 1
            )
        )
    }

    private func window(_ model: SearchPanelModel) -> SearchWindow {
        _ = NSApplication.shared
        let window = SearchWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.model = model
        return window
    }

    @Test func theSecondHalfOfADoubleClickNeverLandsOnTheNextScreen() throws {
        let model = searched([row("A", 0), row("B", 1)])
        let window = window(model)
        #expect(!window.isLatePress(try press(window, .leftMouseDown, clicks: 1)))
        #expect(!window.isLatePress(try press(window, .leftMouseUp, clicks: 1)))
        model.open()
        #expect(window.isLatePress(try press(window, .leftMouseDown, clicks: 2)))
        #expect(window.isLatePress(try press(window, .leftMouseUp, clicks: 2)))
        #expect(!window.isLatePress(try press(window, .leftMouseDown, clicks: 1)))
        #expect(!window.isLatePress(try press(window, .leftMouseUp, clicks: 1)))
        #expect(!window.isLatePress(try press(window, .leftMouseDown, clicks: 2)))
    }

    @Test func fastClicksOnNextResultAllCount() throws {
        let model = searched([row("A", 3), row("B", 2), row("C", 1), row("D", 0)])
        model.open()
        let window = window(model)
        for clicks in 1...3 {
            #expect(!window.isLatePress(try press(window, .leftMouseDown, clicks: clicks)))
            #expect(!window.isLatePress(try press(window, .leftMouseUp, clicks: clicks)))
            model.step(1)
        }
        #expect(model.selection == 3)
    }

    @Test func aDoubleClickOnPlayNeverAnswersTheSoundQuestion() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let tape = try fixture.recording(0, seconds: 4)
        let line = try fixture.speech(0, length: 2, segment: tape)
        let model = searched([line])
        let player = TickScript().player(SilentSounds())
        model.showTimeline([line], player: player)
        await player.load(items: [line], context: fixture.context)
        let window = window(model)
        #expect(!window.isLatePress(try press(window, .leftMouseDown, clicks: 1)))
        #expect(!window.isLatePress(try press(window, .leftMouseUp, clicks: 1)))
        player.askForSound()
        try #require(player.sound == .asking)
        #expect(window.isLatePress(try press(window, .leftMouseDown, clicks: 2)))
        #expect(window.isLatePress(try press(window, .leftMouseUp, clicks: 2)))
        #expect(player.sound == .asking)
    }
}

@MainActor
struct SearchAimTests {
    private func list(_ rows: [SearchItem]) -> (SearchSelectionModel, SearchRowsView) {
        let marks = SearchSelectionModel()
        marks.sync(items: rows, scope: SearchRequest(query: ""))
        return (marks, SearchRowsView(marks: marks))
    }

    @Test func aClickJustAfterTheListMovedStillHitsTheRowYouAimedAt() {
        let old = [row("B", 20), row("A", 10)]
        let (marks, list) = list(old)
        var now: TimeInterval = 50
        list.clock = { now }
        marks.sync(items: [row("C", 30)] + old, scope: SearchRequest(query: ""))
        #expect(list.aimedRow(at: 10) == .row(1))
        now += SearchRowsView.grace
        #expect(list.aimedRow(at: 10) == .row(0))
    }

    @Test func aClickOnARowThatJustLeftDoesNothing() {
        let old = [row("B", 20), row("A", 10)]
        let (marks, list) = list(old)
        list.clock = { 50 }
        marks.sync(items: [old[1]], scope: SearchRequest(query: ""))
        #expect(list.aimedRow(at: 10) == .gone)
        #expect(list.aimedRow(at: 80) == .row(0))
    }

    @Test func aClickAsNewResultsLandNeverOpensADifferentOne() {
        let old = [row("B", 20), row("A", 10)]
        let (marks, list) = list(old)
        var now = 50.0
        list.clock = { now }
        marks.sync(items: [row("X", 5), row("Y", 4), old[0]], scope: SearchRequest(query: "x"))
        #expect(list.aimedRow(at: 10) == .row(2))
        #expect(list.aimedRow(at: 80) == .gone)
        now += SearchRowsView.grace
        #expect(list.aimedRow(at: 10) == .row(0))
    }

    @Test func rightClickOffersTheSameActionsAsTheKeyboard() {
        let (_, list) = list([row("B", 20)])
        var shown: [Int] = []
        var copied: [Int] = []
        list.commands = SearchRowCommands(
            showInTimeline: { shown.append($0) },
            copy: { copied.append($0) }
        )
        let menu = list.menu(forRow: 0)
        #expect(
            menu.items.map(\.title) == ["Open", "Show in Timeline", "Copy Text", "", "Select"]
        )
        for title in ["Show in Timeline", "Copy Text"] {
            let item = menu.item(withTitle: title)
            _ = item?.target?.perform(item?.action, with: item)
        }
        #expect(shown == [0] && copied == [0])
    }
}

@MainActor
struct SearchMemoryAcrossAppsTests {
    private func panel(_ now: @escaping @MainActor () -> TimeInterval) -> SearchPanelController {
        _ = NSApplication.shared
        let panel = SearchPanelController()
        panel.present = { _ in }
        panel.restore = { _ in }
        panel.frontmost = { nil }
        panel.hasModalWindow = { false }
        panel.pointer = { NSPoint(x: 100, y: 100) }
        panel.displays = {
            [PanelDisplay(id: 1, visible: NSRect(x: 0, y: 0, width: 900, height: 640))]
        }
        panel.clock = now
        return panel
    }

    private func clickAway(_ panel: SearchPanelController) throws {
        let window = try #require(panel.window)
        panel.windowDidResignKey(
            Notification(name: NSWindow.didResignKeyNotification, object: window)
        )
        #expect(panel.window == nil)
    }

    @Test func clickingAwayKeepsTheSearchForAFewMinutes() throws {
        var now: TimeInterval = 10
        let panel = panel { now }
        defer { panel.dismiss() }
        panel.show(search: nil, state: MenuState()) { _ in true }
        panel.model?.request.query = "lantern"
        panel.model?.request.app = "Mail"
        panel.model?.period = .today
        try clickAway(panel)
        now += SearchPanelController.memory - 1
        panel.show(search: nil, state: MenuState()) { _ in true }
        #expect(panel.model?.request.query == "lantern" && panel.model?.request.app == "Mail")
        #expect(panel.model?.period == .today)
        try clickAway(panel)
        now += SearchPanelController.memory
        panel.show(search: nil, state: MenuState()) { _ in true }
        #expect(panel.model?.request.query == "" && panel.model?.period == .all)
    }

    @Test func lockingSleepingOrClosingForgetsTheSearch() throws {
        let panel = panel { 10 }
        defer { panel.dismiss() }
        for change in 0..<4 {
            panel.show(search: nil, state: MenuState()) { _ in true }
            panel.model?.request.query = "lantern"
            if change == 3 {
                panel.dismiss(restore: true)
            } else {
                try clickAway(panel)
                var state = MenuState()
                state.isAway = change == 0
                state.isAsleep = change == 1
                if change == 2 {
                    panel.dismiss()
                } else {
                    panel.update(state, away: false, search: nil)
                }
            }
            panel.show(search: nil, state: MenuState()) { _ in true }
            #expect(panel.model?.request.query == "", "\(change)")
            panel.dismiss()
        }
    }
}

@MainActor
@Test func theTimelineKeepsAMomentThatChangedAfterTheSearch() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(-60, updated: -50, app: "Before")
    let current = try fixture.moment(0, updated: 9, app: "Chosen")
    guard case .screen(var older) = current.source else { return }
    older.updatedAt = fixture.start.addingTimeInterval(5)
    var chosen = current
    chosen.source = .screen(older)
    let model = SearchPanelModel()
    model.showMoment(chosen, player: TickScript().player(SilentSounds()))
    let session = try #require(model.timeline)
    await session.player.load(items: session.items, context: fixture.context)
    defer { session.player.stop() }
    #expect(session.player.currentLine == (try timelineSource(current)))
    #expect(session.player.place?.time == fixture.start)
}

@MainActor
@Test func aMomentsTimelineStartsAtThatMomentWithItsNeighbours() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(-300, app: "Far")
    _ = try fixture.moment(-60, updated: -50, app: "Before")
    let chosen = try fixture.moment(0, updated: 5, app: "Chosen")
    _ = try fixture.speech(20, length: 3, text: "After")
    let model = SearchPanelModel()
    model.showMoment(chosen, player: TickScript().player(SilentSounds()))
    let session = try #require(model.timeline)
    await session.player.load(items: session.items, context: fixture.context)
    defer { session.player.stop() }
    let times = session.player.evidence?.lines.map {
        Int($0.start.timeIntervalSince(fixture.start))
    }
    #expect(times == [-60, 0, 20])
    #expect(session.player.currentLine == (try timelineSource(chosen)))
    #expect(session.player.place?.time == fixture.start)
    #expect(!session.player.playing && session.player.sound == .muted)
}
