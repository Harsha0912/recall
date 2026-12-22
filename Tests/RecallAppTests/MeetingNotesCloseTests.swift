import AppKit
import Foundation
import RecallStorage
import Testing

@testable import RecallApp

@MainActor
private final class NotesStage {
    let fixture: PanelSearchFixture
    let board = NSPasteboard(name: NSPasteboard.Name("recall-notes-tests-\(UUID().uuidString)"))
    let notes: MeetingNotesWindow
    var allowed = true
    var finished = 0

    init() throws {
        _ = NSApplication.shared
        fixture = try PanelSearchFixture()
        notes = MeetingNotesWindow(board: board, present: { $0.orderBack(nil) })
    }

    func open() throws -> (NSWindow, MeetingNotesModel) {
        notes.show(
            context: fixture.context,
            start: fixture.start,
            end: fixture.start.addingTimeInterval(20),
            app: .webex,
            isIncomplete: { false },
            canAccess: { [unowned self] in self.allowed }
        )
        return (try #require(notes.window), try #require(notes.model))
    }

    func wait(_ what: String, until done: () -> Bool) async throws {
        for _ in 0..<200 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("Timed out waiting: \(what)")
        throw CancellationError()
    }

    func sheet(on window: NSWindow) async throws -> NSWindow {
        try await wait("the question to appear") { window.attachedSheet != nil }
        return try #require(window.attachedSheet)
    }

    func press(_ index: Int) throws {
        let question = try #require(notes.question)
        question.buttons[index].performClick(nil)
    }

    func key(
        _ text: String,
        _ flags: NSEvent.ModifierFlags,
        in window: NSWindow
    ) throws -> Bool {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: text,
                charactersIgnoringModifiers: text,
                isARepeat: false,
                keyCode: 13
            )
        )
        return window.performKeyEquivalent(with: event)
    }

    func clean() {
        notes.close()
        board.releaseGlobally()
        fixture.clean()
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct MeetingNotesCloseTests {
    @Test func anUntouchedDraftClosesWithoutAQuestion() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        try stage.fixture.audio(2)
        let (window, model) = try stage.open()
        try await stage.wait("the transcript to load") { !model.draft.notes.isEmpty }
        #expect(!model.hasUncopiedEdits)
        window.performClose(nil)
        #expect(window.attachedSheet == nil)
        #expect(!window.isVisible)
        #expect(stage.notes.window == nil)
    }

    @Test func notesOpenAtAReadableSizeAndKeepIt() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        let (window, model) = try stage.open()
        try await stage.wait("the transcript to load") { !model.loading }
        window.contentView?.layoutSubtreeIfNeeded()
        let size = try #require(window.contentView?.frame.size)
        #expect(size.width == 760 && (620...720).contains(size.height))
    }

    @Test(arguments: ["title", "names", "notes"])
    func closingAsksBeforeLosingTypedText(field: String) async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        let (window, model) = try stage.open()
        switch field {
        case "title": model.draft.title = "Lantern review"
        case "names": model.draft.participants = "Guest A"
        default: model.editNotes("Order the ninety")
        }
        let typed = model.draft
        window.performClose(nil)
        let sheet = try await stage.sheet(on: window)
        #expect(!sheet.preventsApplicationTerminationWhenModal)
        #expect(window.isVisible)
        #expect(model.draft == typed)
        try stage.press(1)
        try await stage.wait("the question to go") { window.attachedSheet == nil }
        #expect(window.isVisible)
        #expect(model.draft == typed)
        #expect(stage.notes.window === window)
    }

    @Test func commandWClosesAndAsksLikeTheRedButton() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        let (window, model) = try stage.open()
        model.draft.title = "Lantern review"
        #expect(try stage.key("w", .command, in: window))
        _ = try await stage.sheet(on: window)
        try stage.press(1)
        try await stage.wait("the question to go") { window.attachedSheet == nil }
        model.draft.title = ""
        #expect(try stage.key("w", .command, in: window))
        #expect(!window.isVisible)
    }

    @Test func copyNotesKeepsTheTextThenCloses() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        let (window, model) = try stage.open()
        model.draft.title = "Lantern review"
        model.editNotes("Order the ninety")
        let occasion = model.draft.occasion
        #expect(!occasion.isEmpty)
        window.performClose(nil)
        _ = try await stage.sheet(on: window)
        try stage.press(0)
        try await stage.wait("the window to close") { stage.notes.window == nil }
        #expect(
            stage.board.string(forType: .string) == "Lantern review\n\(occasion)\nOrder the ninety"
        )
        #expect(!window.isVisible)
        #expect(model.draft.notes.isEmpty)
    }

    @Test func discardClosesAndLeavesTheClipboardAlone() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        stage.board.clearContents()
        stage.board.setString("Something else", forType: .string)
        let (window, model) = try stage.open()
        model.editNotes("Order the ninety")
        window.performClose(nil)
        let sheet = try await stage.sheet(on: window)
        let press = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: true))
        press.flags = .maskCommand
        #expect(sheet.performKeyEquivalent(with: try #require(NSEvent(cgEvent: press))))
        try await stage.wait("the window to close") { stage.notes.window == nil }
        #expect(stage.board.string(forType: .string) == "Something else")
        #expect(model.draft.notes.isEmpty)
    }

    @Test func aCopiedDraftClosesOnlyWhileTheClipboardStillHoldsIt() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        let (window, model) = try stage.open()
        model.editNotes("Order the ninety")
        #expect(model.hasUncopiedEdits)
        model.copy(notes: true)
        #expect(!model.hasUncopiedEdits)
        model.editNotes("Order the ninety today")
        #expect(model.hasUncopiedEdits)
        model.copy(notes: true)
        model.copy(notes: false)
        #expect(model.hasUncopiedEdits)
        model.copy(notes: true)
        window.performClose(nil)
        #expect(window.attachedSheet == nil)
        #expect(stage.notes.window == nil)
    }

    @Test func lockingClearsTheDraftAndTheOpenQuestionAtOnce() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        let (window, model) = try stage.open()
        model.draft.title = "Lantern review"
        model.editNotes("Order the ninety")
        stage.notes.askBeforeDiscarding { stage.finished += 1 }
        let sheet = try await stage.sheet(on: window)
        stage.notes.close()
        #expect(model.draft == MeetingNotesDraft())
        #expect(window.contentView == nil)
        #expect(!window.isVisible)
        #expect(!sheet.isVisible)
        #expect(stage.notes.question == nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(stage.finished == 0)
        #expect(stage.board.string(forType: .string) == nil)
    }

    @Test(arguments: [false, true])
    func lostAccessClearsTheDraftWithoutAnAnswer(asking: Bool) async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        let (window, model) = try stage.open()
        model.editNotes("Order the ninety")
        var sheet: NSWindow?
        if asking {
            window.performClose(nil)
            sheet = try await stage.sheet(on: window)
        }
        stage.allowed = false
        try await stage.wait("the draft to clear") { stage.notes.window == nil }
        #expect(model.draft.notes.isEmpty)
        #expect(window.contentView == nil)
        #expect(!window.isVisible)
        #expect(sheet?.isVisible != true)
        #expect(stage.board.string(forType: .string) == nil)
    }

    @Test func anAnswerAfterAccessIsLostCopiesNothing() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        let (window, model) = try stage.open()
        model.editNotes("Order the ninety")
        stage.notes.askBeforeDiscarding { stage.finished += 1 }
        _ = try await stage.sheet(on: window)
        stage.allowed = false
        try stage.press(0)
        try await stage.wait("the window to close") { stage.notes.window == nil }
        #expect(stage.board.string(forType: .string) == nil)
        #expect(stage.finished == 0)
        #expect(model.draft.notes.isEmpty)
    }

    @Test func quittingWaitsForAnAnswerAndCancelKeepsTheDraft() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        stage.notes.askBeforeDiscarding { stage.finished += 1 }
        #expect(stage.finished == 1)
        let (window, model) = try stage.open()
        stage.notes.askBeforeDiscarding { stage.finished += 1 }
        #expect(stage.finished == 2)
        model.editNotes("Order the ninety")
        window.performClose(nil)
        _ = try await stage.sheet(on: window)
        stage.notes.askBeforeDiscarding { stage.finished += 1 }
        try stage.press(1)
        try await stage.wait("the question to go") { window.attachedSheet == nil }
        #expect(stage.finished == 2)
        #expect(model.draft.notes == "Order the ninety")
        stage.notes.askBeforeDiscarding { stage.finished += 1 }
        _ = try await stage.sheet(on: window)
        try stage.press(2)
        try await stage.wait("the quit to go on") { stage.finished == 3 }
        #expect(stage.notes.window == nil)
    }
}
