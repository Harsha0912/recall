import AppKit
import Foundation
import RecallStorage
import Testing
import os

@testable import RecallApp

@MainActor
private final class NotesStage {
    let fixture: PanelSearchFixture
    let board = NSPasteboard(name: NSPasteboard.Name("recall-notes-tests-\(UUID().uuidString)"))
    let notes: MeetingNotesWindow
    var allowed = true
    var finished = 0
    let failing: OSAllocatedUnfairLock<Bool>

    init(failing: Bool = true) throws {
        let failing = OSAllocatedUnfairLock(initialState: failing)
        self.failing = failing
        _ = NSApplication.shared
        fixture = try PanelSearchFixture()
        notes = MeetingNotesWindow(
            board: board,
            keeper: MeetingNoteKeeper(pause: .milliseconds(50), retry: .milliseconds(50)) {
                if failing.withLock({ $0 }) {
                    throw StorageError.sqlite(code: 13, message: "full")
                }
                return try $2.meetingNotes.save($0, isStored: $1, isWanted: $3)
            },
            present: { $0.orderBack(nil) }
        )
    }

    func open(_ note: MeetingNote? = nil) throws -> (NSWindow, MeetingNotesModel) {
        notes.show(
            context: fixture.context,
            start: fixture.start,
            end: fixture.start.addingTimeInterval(20),
            noticed: nil,
            app: .webex,
            microphoneOnly: false,
            soundLost: false,
            soundCameLate: false,
            note: note,
            isIncomplete: { false },
            canAccess: { [unowned self] in self.allowed }
        )
        return (try #require(notes.window), try #require(notes.model))
    }

    func wait(_ what: String, until done: () -> Bool) async throws {
        for _ in 0..<4_800 {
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

private let isVirtualMac: Bool = {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    return sysctlbyname("kern.hv_vmm_present", &value, &size, nil, 0) == 0 && value == 1
}()

@MainActor
@Suite(
    .serialized,
    .timeLimit(.minutes(5)),
    .enabled(if: isVirtualMac, "These tests open windows, so they run only in a virtual Mac")
)
struct MeetingNotesCloseTests {
    @Test func anUntouchedDraftClosesWithoutAQuestion() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        try stage.fixture.audio(2)
        let (window, model) = try stage.open()
        try await stage.wait("the transcript to load") { !model.draft.sections.isEmpty }
        #expect(!model.hasUncopiedEdits)
        window.performClose(nil)
        #expect(window.attachedSheet == nil)
        #expect(!window.isVisible)
        #expect(stage.notes.window == nil)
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

    @Test func movingToALineNeverSelectsItsText() async throws {
        func field(_ view: NSView, _ text: String) -> NSTextField? {
            if let field = view as? NSTextField, field.stringValue == text { return field }
            return view.subviews.lazy.compactMap { field($0, text) }.first
        }
        let stage = try NotesStage()
        defer { stage.clean() }
        let (window, model) = try stage.open()
        model.draft.title = "Lantern review"
        let page = try #require(window.contentView)
        try await stage.wait("the title to show") { field(page, "Lantern review") != nil }
        #expect(window.makeFirstResponder(field(page, "Lantern review")))
        let editor = try #require(window.firstResponder as? NSTextView)
        #expect(editor.selectedRange() == NSRange(location: 14, length: 0))
    }

    @Test func editingKeysWorkWithoutAnEditMenu() async throws {
        func notes(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, text.isEditable, !text.isFieldEditor { return text }
            return view.subviews.lazy.compactMap { notes($0) }.first
        }
        let stage = try NotesStage()
        defer { stage.clean() }
        let (window, model) = try stage.open()
        let page = try #require(window.contentView)
        try await stage.wait("the notes to show") { notes(page) != nil }
        let text = try #require(notes(page))
        #expect(window.makeFirstResponder(text))
        text.insertText("Order the ninety", replacementRange: text.selectedRange())
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.draft.notes == "Order the ninety")
        for (key, flags, left) in [
            ("a", NSEvent.ModifierFlags.command, "Order the ninety"), ("x", .command, ""),
            ("z", .command, "Order the ninety"), ("z", [.command, .shift], ""),
            ("v", .command, "Order the ninety"),
        ] {
            #expect(try stage.key(key, flags, in: window))
            try await Task.sleep(for: .milliseconds(100))
            #expect(model.draft.notes == left)
        }
    }

    @Test func copyNotesKeepsTheTextThenCloses() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        let (window, model) = try stage.open()
        model.draft.title = "Lantern review"
        model.editNotes("Order the ninety")
        window.performClose(nil)
        _ = try await stage.sheet(on: window)
        try stage.press(0)
        try await stage.wait("the window to close") { stage.notes.window == nil }
        #expect(stage.board.string(forType: .string) == "Lantern review\nOrder the ninety")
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

    @Test func updatesWaitOnlyForUncopiedEdits() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        #expect(!stage.notes.blocksUpdates)
        let (_, model) = try stage.open()
        #expect(!stage.notes.blocksUpdates)
        model.editNotes("Order the ninety")
        #expect(stage.notes.blocksUpdates)
        model.copy(notes: true)
        #expect(!stage.notes.blocksUpdates)
        stage.board.clearContents()
        #expect(stage.notes.blocksUpdates)
        stage.notes.close()
        #expect(stage.notes.blocksUpdates)
        stage.failing.withLock { $0 = false }
        try await stage.wait("the note to be saved") { !stage.notes.blocksUpdates }
    }

    @Test func aQuitFromOutsideIsRefusedAndNeverHappensLater() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        #expect(!stage.notes.refusesToQuit())
        let (window, model) = try stage.open()
        #expect(!stage.notes.refusesToQuit())
        model.editNotes("Order the ninety")
        #expect(stage.notes.refusesToQuit())
        _ = try await stage.sheet(on: window)
        #expect(stage.notes.question?.messageText.contains("didn’t quit") == true)
        #expect(stage.notes.refusesToQuit())
        #expect(window.level == .floating)
        try stage.press(1)
        try await stage.wait("the question to go") { window.attachedSheet == nil }
        #expect(window.level == .normal)
        #expect(model.draft.notes == "Order the ninety")
        stage.notes.askBeforeDiscarding(.quitting) { stage.finished += 1 }
        _ = try await stage.sheet(on: window)
        #expect(stage.notes.refusesToQuit())
        try stage.press(0)
        try await stage.wait("the notes to close") { stage.notes.window == nil }
        try await Task.sleep(for: .milliseconds(200))
        #expect(stage.finished == 0)
        #expect(stage.board.string(forType: .string) == "Order the ninety")
        #expect(!stage.notes.refusesToQuit())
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

    @Test func savedNotesCloseAndQuitWithoutAQuestion() async throws {
        let stage = try NotesStage(failing: false)
        defer { stage.clean() }
        let store = stage.fixture.context.database.meetingNotes
        for quitting in [false, true] {
            let (window, model) = try stage.open()
            model.editNotes("Order the ninety \(quitting)")
            if quitting {
                #expect(!stage.notes.refusesToQuit())
                stage.notes.close()
            } else {
                window.performClose(nil)
            }
            #expect(window.attachedSheet == nil)
            #expect(!window.isVisible)
            #expect(
                try store.note(id: model.noteID)?.content.notes == "Order the ninety \(quitting)"
            )
        }
    }

    @Test func lockingSavesTheLastWordsAndStillClearsThePage() async throws {
        let stage = try NotesStage(failing: false)
        defer { stage.clean() }
        let (window, model) = try stage.open()
        model.editNotes("Order the ninety")
        stage.notes.close()
        #expect(model.draft == MeetingNotesDraft())
        #expect(window.contentView == nil)
        try await stage.wait("the save") { !stage.notes.keeper.isWaiting }
        let store = stage.fixture.context.database.meetingNotes
        #expect(try store.note(id: model.noteID)?.content.notes == "Order the ninety")
    }

    @Test func deleteNotesAsksFirstAndThenRemovesOnlyThisNote() async throws {
        let stage = try NotesStage(failing: false)
        defer { stage.clean() }
        let database = stage.fixture.context.database
        try stage.fixture.audio(2)
        let (window, model) = try stage.open()
        model.editNotes("Order the ninety")
        #expect(stage.notes.keeper.saveNow())
        for button in ["Cancel", "Delete Notes"] {
            stage.notes.askToDelete(from: database)
            let sheet = try await stage.sheet(on: window)
            func find(_ view: NSView) -> NSButton? {
                if let found = view as? NSButton, found.title == button { return found }
                return view.subviews.lazy.compactMap { find($0) }.first
            }
            let content = try #require(sheet.contentView)
            try #require(find(content)).performClick(nil)
            try await stage.wait("the question to go") { window.attachedSheet == nil }
            if button == "Cancel" {
                #expect(try database.meetingNotes.note(id: model.noteID) != nil)
                #expect(window.isVisible)
            }
        }
        try await stage.wait("the delete") {
            (try? database.meetingNotes.newest(limit: 5).isEmpty) == true
        }
        #expect(stage.notes.window == nil)
        #expect(
            try database.transcripts.segments(from: .distantPast, to: .distantFuture).count == 1
        )
    }

    @Test func deleteRecentSavesThenClosesSoNothingComesBack() async throws {
        let stage = try NotesStage(failing: false)
        defer { stage.clean() }
        let database = stage.fixture.context.database
        let (_, model) = try stage.open()
        model.editNotes("Order the ninety")
        stage.notes.closeForDeletion(from: Date() - 60)
        #expect(stage.notes.window == nil)
        #expect(try database.deleteRecords(from: Date() - 60, to: .distantFuture).meetingNotes == 1)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try database.meetingNotes.newest(limit: 5).isEmpty)
    }

    @Test(arguments: [false, true])
    func quittingNeverDropsAnUnsavedNoteThatIsNotOnScreen(another: Bool) async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        let (_, model) = try stage.open()
        model.editNotes("Order the ninety")
        let id = model.noteID
        stage.notes.close()
        if another {
            stage.notes.show(
                context: stage.fixture.context,
                start: stage.fixture.start + 100,
                end: stage.fixture.start + 120,
                noticed: nil,
                app: .webex,
                microphoneOnly: false,
                soundLost: false,
                soundCameLate: false,
                isIncomplete: { false },
                canAccess: { true }
            )
            #expect(stage.notes.model?.noteID != id)
        }
        #expect(stage.notes.blocksUpdates)
        stage.notes.reopen = { _ = try? stage.open($0) }
        #expect(stage.notes.refusesToQuit())
        #expect(stage.notes.model?.noteID == id)
        #expect(stage.notes.model?.draft.notes == "Order the ninety")
        #expect(stage.notes.question != nil)
        stage.failing.withLock { $0 = false }
        #expect(!stage.notes.refusesToQuit())
    }

    @Test func aBlankUnsavedNoteNeverHidesOneWithWordsWhenQuitting() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        func show(_ note: MeetingNote?, after seconds: Double) throws -> MeetingNotesModel {
            stage.notes.show(
                context: stage.fixture.context,
                start: note?.start ?? stage.fixture.start + seconds,
                end: note?.end ?? stage.fixture.start + seconds + 20,
                noticed: nil,
                app: .webex,
                microphoneOnly: false,
                soundLost: false,
                soundCameLate: false,
                note: note,
                isIncomplete: { false },
                canAccess: { true }
            )
            return try #require(stage.notes.model)
        }
        for (seconds, words) in [(0.0, ""), (100, "Order the ninety"), (200, "")] {
            let model = try show(nil, after: seconds)
            model.editNotes("Something")
            model.editNotes(words)
            stage.notes.close()
        }
        #expect(stage.notes.keeper.waitingNotes.count == 3)
        stage.notes.reopen = { _ = try? show($0, after: 0) }
        #expect(stage.notes.refusesToQuit())
        #expect(stage.notes.model?.draft.notes == "Order the ninety")
    }

    @Test func copyingWhileClosingStillSavesOnceTheDiskHasRoom() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        let (window, model) = try stage.open()
        let id = model.noteID
        model.editNotes("Order the ninety")
        window.performClose(nil)
        _ = try await stage.sheet(on: window)
        try stage.press(0)
        try await stage.wait("the window to close") { stage.notes.window == nil }
        stage.failing.withLock { $0 = false }
        try await stage.wait("the save") { !stage.notes.keeper.isWaiting }
        let store = stage.fixture.context.database.meetingNotes
        #expect(try store.note(id: id)?.content.notes == "Order the ninety")
    }

    @Test func copyingAfterARefusedQuitStillSavesOnceTheDiskHasRoom() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        let (window, model) = try stage.open()
        let id = model.noteID
        model.editNotes("Order the ninety")
        #expect(stage.notes.refusesToQuit())
        _ = try await stage.sheet(on: window)
        try stage.press(0)
        try await stage.wait("the window to close") { stage.notes.window == nil }
        #expect(stage.notes.keeper.isWaiting(id))
        #expect(!stage.notes.blocksUpdates)
        #expect(!stage.notes.refusesToQuit())
        stage.failing.withLock { $0 = false }
        try await stage.wait("the save") { !stage.notes.keeper.isWaiting }
        let store = stage.fixture.context.database.meetingNotes
        #expect(try store.note(id: id)?.content.notes == "Order the ninety")
    }

    @Test func deleteRecentKeepsAnUnsavedNoteFromBeforeThatTime() async throws {
        let stage = try NotesStage()
        defer { stage.clean() }
        let (_, model) = try stage.open()
        model.editNotes("Order the ninety")
        #expect(stage.notes.keeper.waitingIDs(from: Date() - 60) == [model.noteID])
        #expect(stage.notes.keeper.waitingIDs(from: Date() + 60).isEmpty)
        stage.notes.closeForDeletion(from: Date() + 60)
        #expect(stage.notes.keeper.waitingNotes.first?.content.notes == "Order the ninety")
        stage.notes.closeForDeletion(from: Date() - 60)
        #expect(!stage.notes.keeper.isWaiting)
    }

    @Test func anUnknownDeleteTimeNeverStoresANoteForTheFirstTime() async throws {
        let stage = try NotesStage(failing: false)
        defer { stage.clean() }
        let (_, model) = try stage.open()
        model.editNotes("Order the ninety")
        stage.notes.closeForDeletion()
        await stage.notes.keeper.settled()
        #expect(!stage.notes.keeper.isWaiting)
        #expect(try stage.fixture.context.database.meetingNotes.newest(limit: 5).isEmpty)
    }

    @Test(arguments: [false, true])
    func openingANoteAgainNeverBringsBackAnOlderCopy(closed: Bool) async throws {
        let stage = try NotesStage(failing: closed)
        defer { stage.clean() }
        let (window, model) = try stage.open()
        model.editNotes("Order the ninety")
        stage.notes.keeper.saveNow()
        var old = try #require(
            closed
                ? stage.notes.keeper.waitingNotes.first
                : try stage.fixture.context.database.meetingNotes.note(id: model.noteID)
        )
        old.start += 0.000_1
        model.editNotes("Order the ninety today")
        if closed { stage.notes.close() }
        let (again, reopened) = try stage.open(old)
        #expect((again === window) == !closed)
        #expect(reopened.draft.notes == "Order the ninety today")
    }
}
