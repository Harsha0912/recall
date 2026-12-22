import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

@MainActor
private final class SelectedText: NSTextView {
    var copies = 0
    override func copy(_ sender: Any?) { copies += 1 }
}

@MainActor
private final class StillText: NSView {
    var copies = 0
    var board: NSPasteboard?
    override var acceptsFirstResponder: Bool { true }

    @objc func copy(_ sender: Any?) {
        copies += 1
        board?.clearContents()
        board?.setString("chosen", forType: .string)
    }
}

@MainActor
struct CopyOpenedTextTests {
    private func opened(
        _ texts: String...,
        in fixture: TimelineFixture,
        on board: NSPasteboard
    ) async throws -> (SearchPanelModel, MomentDetailModel) {
        let model = SearchPanelModel()
        model.clipboard = { board }
        model.access = { true }
        model.request.query = "plan"
        let items = try texts.enumerated().map {
            try fixture.moment(TimeInterval($0.offset * 60), text: $0.element)
        }
        model.accept(SearchResponse(items: items, mode: .keyword), for: model.request)
        model.open()
        let player = MomentDetailModel()
        model.detailPlayer = player
        try await load(player, for: model, in: fixture)
        return (model, player)
    }

    private func load(
        _ player: MomentDetailModel,
        for model: SearchPanelModel,
        in fixture: TimelineFixture
    ) async throws {
        await player.load(item: try #require(model.detail), context: fixture.context)
        try #require(player.canShowDetails)
    }

    private func board() -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("recall-copy-\(UUID().uuidString)"))
        board.clearContents()
        board.setString("mine", forType: .string)
        return board
    }

    private func window(_ model: SearchPanelModel, focus: NSView? = nil) throws -> SearchWindow {
        let window = SearchWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.model = model
        if let focus {
            window.contentView?.addSubview(focus)
            try #require(window.makeFirstResponder(focus))
        }
        return window
    }

    private func commandC(_ plain: String = "c", _ typed: String = "c") throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: .command,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: typed,
                charactersIgnoringModifiers: plain,
                isARepeat: false,
                keyCode: 8
            )
        )
    }

    @Test func copyTakesTheSavedTextExactlyAsItWas() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let text = "Inbox\nDrafts\nSent\nArchive\nThe signs are ready for the river path now."
        let board = board()
        defer { board.releaseGlobally() }
        let (model, player) = try await opened(text, in: fixture, on: board)
        defer { player.stop() }
        #expect(model.copyText())
        #expect(board.string(forType: .string) == text)
        #expect(model.copied?.text == "Copied text" && model.copied?.worked == true)
        board.clearContents()
        #expect(try window(model).performKeyEquivalent(with: commandC()))
        #expect(board.string(forType: .string) == text)
        board.clearContents()
        #expect(try window(model).performKeyEquivalent(with: commandC("с", "c")))
        #expect(board.string(forType: .string) == text)
    }

    @Test func textYouSelectedWinsHoweverYouSelectedIt() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let board = board()
        defer { board.releaseGlobally() }
        let (model, player) = try await opened("The whole moment", in: fixture, on: board)
        defer { player.stop() }
        let text = SelectedText(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        text.string = "The whole moment"
        let editing = try window(model, focus: text)
        text.setSelectedRange(NSRange(location: 4, length: 5))
        #expect(try editing.performKeyEquivalent(with: commandC()))
        #expect(text.copies == 1 && board.string(forType: .string) == "mine")
        text.setSelectedRange(NSRange(location: 4, length: 0))
        #expect(try editing.performKeyEquivalent(with: commandC()))
        #expect(text.copies == 1 && board.string(forType: .string) == "The whole moment")

        let still = StillText(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        still.board = board
        #expect(try window(model, focus: still).performKeyEquivalent(with: commandC()))
        #expect(still.copies == 1 && board.string(forType: .string) == "chosen")
        still.board = nil
        #expect(try window(model, focus: still).performKeyEquivalent(with: commandC()))
        #expect(board.string(forType: .string) == "The whole moment")
    }

    @Test func nothingIsCopiedOnceAccessEndsNotEvenASelection() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let board = board()
        defer { board.releaseGlobally() }
        let (model, player) = try await opened("Text", in: fixture, on: board)
        defer { player.stop() }
        model.access = { false }
        let text = SelectedText(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        text.string = "Text"
        let editing = try window(model, focus: text)
        text.setSelectedRange(NSRange(location: 0, length: 4))
        #expect(try editing.performKeyEquivalent(with: commandC()))
        #expect(!model.copyText())
        #expect(text.copies == 0 && model.copied == nil)
        #expect(board.string(forType: .string) == "mine")
    }

    @Test func theSearchFieldKeepsItsOwnCopy() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let board = board()
        defer { board.releaseGlobally() }
        let (model, player) = try await opened("Text", in: fixture, on: board)
        defer { player.stop() }
        model.back()
        #expect(!model.copyText())
        let text = SelectedText(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        text.string = "typed"
        let editing = try window(model, focus: text)
        text.setSelectedRange(NSRange(location: 0, length: 5))
        #expect(try editing.performKeyEquivalent(with: commandC()))
        #expect(text.copies == 1 && board.string(forType: .string) == "mine")
    }

    @Test func aFailureIsNotShownAsACopyAndLeavesWithItsMoment() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let board = board()
        defer { board.releaseGlobally() }
        let (model, player) = try await opened("", "Second", in: fixture, on: board)
        defer { player.stop() }
        #expect(!model.copyText())
        #expect(model.copied?.text == "No text to copy" && model.copied?.worked == false)
        #expect(board.string(forType: .string) == "mine")
        model.back()
        #expect(model.copied == nil)
        model.selection = 1
        model.open()
        try await load(player, for: model, in: fixture)
        #expect(model.copyText() && model.copied?.worked == true)
        model.back()
        #expect(model.copied == nil)
    }

    @Test func aMomentIsNotCopiedBeforeItOpensOrOnceItIsGone() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let board = board()
        defer { board.releaseGlobally() }
        let (model, player) = try await opened("Text", in: fixture, on: board)
        defer { player.stop() }
        let text = SelectedText(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        text.string = "Text"
        let editing = try window(model, focus: text)
        text.setSelectedRange(NSRange(location: 0, length: 4))

        let opening = MomentDetailModel()
        model.detailPlayer = opening
        #expect(try editing.performKeyEquivalent(with: commandC()))
        #expect(!model.copyText())
        #expect(model.copied == nil)

        try fixture.context.database.moments.delete(
            from: fixture.start.addingTimeInterval(-1),
            to: fixture.start.addingTimeInterval(1)
        )
        await opening.load(item: try #require(model.detail), context: fixture.context)
        defer { opening.stop() }
        try #require(opening.message != nil)
        #expect(try editing.performKeyEquivalent(with: commandC()))
        #expect(!model.copyText())
        #expect(model.copied?.text == "This moment is no longer available")
        #expect(text.copies == 0 && board.string(forType: .string) == "mine")
    }

    @Test func aMomentDeletedWhileItIsOpenIsNotCopied() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let board = board()
        defer { board.releaseGlobally() }
        let (model, player) = try await opened("Text", in: fixture, on: board)
        defer { player.stop() }
        let text = SelectedText(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        text.string = "Text"
        let editing = try window(model, focus: text)
        text.setSelectedRange(NSRange(location: 0, length: 4))
        try fixture.context.database.moments.delete(
            from: fixture.start.addingTimeInterval(-1),
            to: fixture.start.addingTimeInterval(1)
        )
        #expect(player.canShowDetails)
        #expect(!model.copyText())
        #expect(model.copied?.text == "This moment is no longer available")
        #expect(try editing.performKeyEquivalent(with: commandC()))
        #expect(text.copies == 0 && board.string(forType: .string) == "mine")
    }

    @Test(.opensAWindow) func copyingAsksThePanelForAccess() throws {
        #expect(!SearchPanelModel().access())
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let panel = SearchPanelController()
        panel.restore = { _ in }
        panel.present = {
            $0.alphaValue = 0
            $0.hasShadow = false
            $0.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
            $0.orderBack(nil)
        }
        var state = MenuState()
        state.isDatabaseOpen = true
        var allowed = true
        panel.show(search: fixture.panel.search, state: state) { _ in allowed }
        defer { panel.dismiss() }
        let model = try #require(panel.model)
        try #require(panel.window?.isVisible == true)
        #expect(model.access())
        allowed = false
        #expect(!model.access())
        allowed = true
        panel.dismiss()
        #expect(!model.access())
    }
}
