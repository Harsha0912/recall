import AppKit
import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallApp
@testable import RecallStorage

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
private final class CopiedQuery: NSTextView {
    var copies = 0
    override func copy(_ sender: Any?) { copies += 1 }
}

@MainActor
private func board() -> NSPasteboard {
    NSPasteboard(name: NSPasteboard.Name("recall-flow-\(UUID().uuidString)"))
}

@MainActor
private func searched(_ rows: [SearchItem]) -> SearchPanelModel {
    let model = SearchPanelModel()
    model.access = { true }
    model.request.query = "plan"
    model.accept(SearchResponse(items: rows, mode: .keyword), for: model.request)
    return model
}

@MainActor
private func searched(
    _ texts: [String],
    in fixture: TimelineFixture,
    on board: NSPasteboard
) throws -> SearchPanelModel {
    let items = try texts.enumerated().map {
        try fixture.moment(TimeInterval(($0.offset - texts.count) * 60), text: $0.element)
    }
    let model = searched(items.reversed())
    var state = MenuState()
    state.isDatabaseOpen = true
    model.update(state, search: fixture.panel.search)
    try #require(model.items.count == texts.count && !model.loading)
    model.clipboard = { board }
    board.clearContents()
    board.setString("mine", forType: .string)
    return model
}

@MainActor
struct SearchFlowTests {
    let rows = [row("Third", 30), row("Second", 20), row("First", 10)]

    @Test func copyTakesTheSelectedResultWithoutOpeningIt() throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let board = board()
        defer { board.releaseGlobally() }
        let model = try searched(["First", "Second", "Third"], in: fixture, on: board)
        model.move(1)
        #expect(model.copyText())
        #expect(board.string(forType: .string) == "Second")
        #expect(model.copied?.text == "Copied text" && model.detail == nil)
        model.move(1)
        #expect(model.copied == nil)
        model.marks.toggle(at: 0)
        model.marks.toggle(at: 2)
        #expect(model.copyText())
        #expect(board.string(forType: .string) == "First\n\nThird")
        #expect(model.copied?.text == "Copied text from 2 moments")
        #expect(model.copyText(at: 1))
        #expect(board.string(forType: .string) == "Second")
    }

    @Test func copyLeavesTheClipboardAloneWithoutAccessTextOrResults() throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let board = board()
        defer { board.releaseGlobally() }
        let model = try searched(["Words", ""], in: fixture, on: board)
        #expect(!model.copyText())
        #expect(model.copied?.text == "No text to copy" && model.copied?.worked == false)
        model.move(1)
        model.access = { false }
        #expect(!model.copyText() && model.copied == nil)
        model.access = { true }
        model.request.query = "next"
        #expect(!model.copyText())
        #expect(board.string(forType: .string) == "mine")
    }

    @Test func newSpeechNeverLetsDeletedSpeechBeCopied() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let board = board()
        defer { board.releaseGlobally() }
        let model = try searched(["First"], in: fixture, on: board)
        let line = try fixture.speech(100, text: "Deleted words")
        model.accept(SearchResponse(items: [line], mode: .keyword), for: model.request)
        let player = MomentDetailModel()
        defer { player.stop() }
        await player.load(item: line, context: fixture.context)
        #expect(try model.copyText() && player.isSaved())
        #expect(board.string(forType: .string) == "Deleted words")
        board.clearContents()
        board.setString("mine", forType: .string)
        try fixture.context.database.transcripts.delete(
            from: fixture.start.addingTimeInterval(99),
            to: fixture.start.addingTimeInterval(103)
        )
        let next = try fixture.speech(200, text: "New words")
        guard case .audio(let old) = line.source, case .audio(let new) = next.source else { return }
        try #require(old.id == new.id)
        #expect(try !model.copyText() && !player.isSaved())
        #expect(board.string(forType: .string) == "mine")
    }

    @Test func aFailedLookupCopiesNothingAndCallsNothingGone() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let board = board()
        defer { board.releaseGlobally() }
        let model = try searched(["First", "Second"], in: fixture, on: board)
        let item = try #require(model.items.first)
        let player = MomentDetailModel()
        defer { player.stop() }
        await player.load(item: item, context: fixture.context)
        try #require(player.canShowDetails)
        let storage = fixture.context.database.database
        try storage.locked { _ = try storage.prepare("DROP TABLE moments").step() }

        #expect(!model.copyText())
        #expect(model.copied?.text == "Couldn’t copy. Try again.")
        model.move(1)
        model.marks.toggle(at: 0)
        model.marks.toggle(at: 1)
        #expect(model.copied == nil)
        #expect(!model.copyText())
        #expect(model.copied?.text == "Couldn’t copy. Try again.")
        model.move(-1)
        model.open()
        model.detailPlayer = player
        #expect(!model.copyText())
        #expect(model.copied?.text == "Couldn’t copy. Try again.")
        #expect(board.string(forType: .string) == "mine")

        let late = MomentDetailModel()
        await late.load(item: item, context: fixture.context)
        #expect(late.message == "Recall couldn’t load this moment.")
        let timeline = TimelinePlayerModel()
        defer { timeline.stop() }
        await timeline.load(items: [item], context: fixture.context)
        #expect(timeline.message == "Recall couldn’t load this timeline. Open it again.")
    }

    @Test func aMomentThatCannotBeCheckedIsNotReportedAsDeleted() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        guard case .screen(let moment) = try fixture.moment(0).source else { return }
        let database = fixture.context.database
        _ = try await MomentDetailSnapshot.frames(for: moment, database: database)
        let storage = database.database
        try storage.locked { _ = try storage.prepare("DROP TABLE transcript_segments").step() }
        let error = await #expect(throws: (any Error).self) {
            _ = try await MomentDetailSnapshot.frames(for: moment, database: database)
        }
        #expect(try !OpeningProblem.isGone(#require(error)))
    }

    @Test func aDeletedMomentIsNotCopiedFromAnOldList() throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let board = board()
        defer { board.releaseGlobally() }
        let model = try searched(["First", "Second"], in: fixture, on: board)
        try fixture.context.database.moments.delete(
            from: fixture.start.addingTimeInterval(-61),
            to: fixture.start.addingTimeInterval(-59)
        )
        #expect(!model.copyText())
        #expect(model.copied?.text == "No longer available")
        #expect(board.string(forType: .string) == "mine")
        model.marks.toggle(at: 0)
        model.marks.toggle(at: 1)
        #expect(model.copyText())
        #expect(board.string(forType: .string) == "First")
        #expect(model.copied?.text == "Copied text")
    }

    @Test func commandCCopiesTheHighlightedTextOrTheResultYouMovedTo() throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let board = board()
        defer { board.releaseGlobally() }
        let model = try searched(["First", "Second"], in: fixture, on: board)
        let window = SearchWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.model = model
        let query = CopiedQuery(frame: NSRect(x: 0, y: 0, width: 200, height: 20))
        query.isFieldEditor = true
        query.string = "plan"
        window.contentView?.addSubview(query)
        try #require(window.makeFirstResponder(query))
        query.setSelectedRange(NSRange(location: 0, length: 4))
        let press = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: .command,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "c",
                charactersIgnoringModifiers: "c",
                isARepeat: false,
                keyCode: 8
            )
        )
        #expect(window.performKeyEquivalent(with: press))
        #expect(query.copies == 1 && board.string(forType: .string) == "mine")
        window.leaveQuery()
        #expect(query.selectedRange() == NSRange(location: 4, length: 0))
        #expect(window.performKeyEquivalent(with: press))
        #expect(query.copies == 1 && board.string(forType: .string) == "Second")
    }

    @Test func downAndReturnPressedWhileSearchingOpenTheRowYouMeant() {
        let model = searched(rows)
        model.request.query = "other"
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
        model.request.query = "other"
        model.move(2)
        model.openTimeline()
        model.request.query = "others"
        model.accept(SearchResponse(items: rows, mode: .keyword), for: model.request)
        #expect(model.selection == 0 && model.detail == nil && model.timeline == nil)
    }

    @Test func rowsForEarlierLettersWorkWhileTheNextSearchRuns() {
        let model = searched(rows)
        model.request.query = "plan b"
        #expect(model.loading && !model.searching && !model.showsOlderResults)
        #expect(model.listTitle == "Top matches for “plan”")
        model.move(1)
        model.open()
        #expect(model.detail == rows[1])
        model.step(1)
        #expect(model.detail == rows[2])
        model.back()
        model.openTimeline(at: 0)
        #expect(model.timeline?.player.around == rows[0])
        model.closeTimeline()
        #expect(model.selection == 0)
    }

    @Test func otherWordsKeepTheOldRowsNamedAndOutOfReach() {
        let model = searched(rows)
        model.request.query = "other"
        #expect(model.searching && model.showsOlderResults && !model.isCleared)
        #expect(model.listTitle == "Top matches for “plan”")
        model.open()
        #expect(model.detail == nil)
    }

    @Test func clearingTheFieldHidesTheOldRowsUntilNewOnesArrive() {
        let model = searched(rows)
        model.request.query = ""
        #expect(model.isCleared)
        model.request.query = "plane"
        #expect(model.isCleared)
        model.accept(SearchResponse(items: rows, mode: .keyword), for: model.request)
        #expect(!model.isCleared)
        model.request.query = ""
        model.accept(SearchResponse(items: rows, mode: .keyword), for: model.request)
        model.request.query = "o"
        #expect(!model.isCleared && model.searching)
        #expect(model.listTitle == "Latest moments")
    }

    @Test func clearingAPhraseHidesTheOldRowsToo() {
        let model = SearchPanelModel()
        model.request.phrase = true
        model.request.query = "plan"
        model.accept(SearchResponse(items: rows, mode: .keyword), for: model.request)
        model.request.query = ""
        #expect(model.isCleared)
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

    @Test func tryingAgainListensToTheKeysThoughTheFailureLostThePickedRow() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let model = SearchPanelModel()
        model.request.mode = .meaning
        model.request.query = "plan"
        model.accept(SearchResponse(items: rows, mode: .meaning), for: model.request)
        model.move(1)
        model.request.query = "plan b"
        await model.refresh(model.request, using: fixture.search)
        try #require(model.error != nil)
        model.retry()
        model.move(1)
        model.open()
        model.accept(SearchResponse(items: rows, mode: .meaning), for: model.request)
        #expect(model.detail == rows[1])
    }

    @Test func typingAfterAFailedSearchClearsTheOldError() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let model = SearchPanelModel()
        model.request.query = "plan"
        model.request.mode = .meaning
        await model.refresh(model.request, using: fixture.search)
        try #require(model.error != nil)
        let failed = model.request
        model.request.query = "plan b"
        #expect(model.error == nil && model.loading)
        model.request = failed
        #expect(model.loading)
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
        #expect(model.noMatchAdvice.contains("Today and Mail"))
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

    @Test func aClickAfterAScrolledListWasReplacedStillHitsTheRowYouAimedAt() {
        let old = (0..<30).map { row("Old \($0)", 100 - Double($0)) }
        let (marks, list) = list(old)
        list.clock = { 50 }
        let stride = list.layout.stride
        let replaced = SearchRequest(query: "x")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        scroll.documentView = list
        list.update(query: "", cursor: 0, completed: SearchRequest(query: ""))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: stride * 10))
        #expect(list.visibleRect.minY == stride * 10)
        let fresh = (0..<20).map { row("New \($0)", 300 - Double($0)) }
        marks.sync(items: [fresh[0], fresh[1], old[10]] + fresh[2...], scope: replaced)
        list.update(query: "x", cursor: 0, completed: replaced)
        #expect(list.visibleRect.minY == 0)
        #expect(list.aimedRow(at: 10) == .row(2))
        #expect(list.aimedRow(at: stride + 10) == .gone)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: stride * 4))
        #expect(list.aimedRow(at: stride * 4 + 10) == .row(4))
    }

    @Test func aClickAsAnEarlyListLandsHitsTheRowYouAimedAtThoughItScrolledToThePickedOne() {
        let old = (0..<30).map { row("Old \($0)", 100 - Double($0)) }
        let (marks, list) = list(old)
        list.clock = { 50 }
        let stride = list.layout.stride
        let replaced = SearchRequest(query: "x")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        scroll.documentView = list
        list.update(query: "", cursor: 0, completed: SearchRequest(query: ""))
        let fresh = (0..<20).map { row("New \($0)", 300 - Double($0)) }
        marks.sync(items: [fresh[0], old[1], old[0]] + fresh[1...], scope: replaced)
        list.update(query: "x", cursor: 12, completed: replaced)
        let top = list.visibleRect.minY
        #expect(top > stride * 3)
        #expect(list.aimedRow(at: top + 10) == .row(2))
        #expect(list.aimedRow(at: top + stride + 10) == .row(1))
    }

    @Test func aClickOnTheFirstListAfterClearingHitsTheRowUnderThePointer() {
        let old = [row("B", 20), row("A", 10)]
        let (marks, list) = list(old)
        list.clock = { 50 }
        list.concealed = true
        marks.sync(items: [row("C", 30)] + old, scope: SearchRequest(query: "x"))
        #expect(list.aimedRow(at: 10) == .row(0))
        #expect(list.aimedRow(at: list.layout.stride + 10) == .row(1))
    }

    @Test func onlyAFinishedListLoadsItsPictures() async throws {
        let rows = (0..<3).map { row("Row \($0)", 100 - Double($0)) }
        let (_, list) = list(rows)
        let pictures = SearchPictures(load: { _ in nil }, allowed: { true })
        defer { pictures.clear() }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        scroll.documentView = list
        list.loadsPictures = false
        list.pictures = pictures
        list.update(query: "", cursor: 0, completed: SearchRequest(query: ""))
        #expect(!pictures.isLoading)
        list.loadsPictures = true
        list.update(query: "", cursor: 0, completed: SearchRequest(query: ""))
        #expect(pictures.isLoading)
        await pictures.settled()
    }

    @Test func aClickAfterYouScrollALongerListHitsTheRowUnderThePointer() {
        let old = (0..<30).map { row("Old \($0)", 100 - Double($0)) }
        let (marks, list) = list(old)
        list.clock = { 50 }
        let stride = list.layout.stride
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        scroll.documentView = list
        list.update(query: "", cursor: 0, completed: SearchRequest(query: ""))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: stride * 10))
        let more = (30..<60).map { row("Old \($0)", 100 - Double($0)) }
        marks.sync(items: old + more, scope: SearchRequest(query: ""))
        #expect(list.aimedRow(at: stride * 10 + 10) == .row(10))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: stride * 20))
        #expect(list.aimedRow(at: stride * 20 + 10) == .row(20))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: stride * 40))
        #expect(list.aimedRow(at: stride * 40 + 10) == .row(40))
    }

    @Test func scrollingAfterNewRowsArriveAimsAtWhatIsShownNow() {
        let old = (0..<30).map { row("Old \($0)", 100 - Double($0)) }
        let (marks, list) = list(old)
        list.clock = { 50 }
        let stride = list.layout.stride
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        scroll.documentView = list
        list.update(query: "", cursor: 0, completed: SearchRequest(query: ""))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: stride * 10))
        marks.sync(items: [row("New", 200)] + old, scope: SearchRequest(query: ""))
        #expect(list.aimedRow(at: stride * 10 + 10) == .row(11))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: stride * 12))
        #expect(list.aimedRow(at: stride * 12 + 10) == .row(12))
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
