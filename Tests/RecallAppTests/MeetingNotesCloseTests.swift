import AppKit
import Foundation
import RecallStorage
import Testing

@testable import RecallApp

private let recordsExit: Void = {
    guard getenv("RECALL_EXIT_TRACE") != nil else { return }
    _ = atexit {
        guard let path = getenv("RECALL_EXIT_TRACE") else { return }
        let file = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard file >= 0 else { return }
        var frames = [UnsafeMutableRawPointer?](repeating: nil, count: 64)
        let count = backtrace(&frames, 64)
        backtrace_symbols_fd(&frames, count, file)
        close(file)
    }
}()

@MainActor
private final class NotesStage {
    let fixture: PanelSearchFixture
    let board = NSPasteboard(name: NSPasteboard.Name("recall-notes-tests-\(UUID().uuidString)"))
    let notes: MeetingNotesWindow
    var allowed = true
    var finished = 0

    init() async throws {
        _ = recordsExit
        KeptMainLoop.keep()
        while !KeptMainLoop.isKept { try await Task.sleep(for: .milliseconds(5)) }
        _ = NSApplication.shared
        fixture = try PanelSearchFixture()
        notes = MeetingNotesWindow(board: board, present: { $0.orderBack(nil) })
    }

    func open() throws -> (NSWindow, MeetingNotesModel) {
        notes.show(
            context: fixture.context,
            start: fixture.start,
            end: fixture.start.addingTimeInterval(20),
            noticed: nil,
            app: .webex,
            microphoneOnly: false,
            soundLost: false,
            soundCameLate: false,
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
        let stage = try await NotesStage()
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
        let stage = try await NotesStage()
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
        let stage = try await NotesStage()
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
        let stage = try await NotesStage()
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
        let stage = try await NotesStage()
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
        let stage = try await NotesStage()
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
        let stage = try await NotesStage()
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
        let stage = try await NotesStage()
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
        let stage = try await NotesStage()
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
        let stage = try await NotesStage()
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
        let stage = try await NotesStage()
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
        let stage = try await NotesStage()
        defer { stage.clean() }
        #expect(!stage.notes.blocksUpdates)
        let (_, model) = try stage.open()
        #expect(!stage.notes.blocksUpdates)
        #expect(stage.notes.updateWait == nil)
        model.editNotes("Order the ninety")
        #expect(stage.notes.blocksUpdates)
        #expect(stage.notes.updateWait == .held(.userInteraction))
        model.copy(notes: true)
        #expect(!stage.notes.blocksUpdates)
        #expect(stage.notes.updateWait == nil)
        stage.board.clearContents()
        #expect(stage.notes.blocksUpdates)
        stage.notes.close()
        #expect(!stage.notes.blocksUpdates)
    }

    @Test func aQuitFromOutsideIsRefusedAndNeverHappensLater() async throws {
        let stage = try await NotesStage()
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
        let stage = try await NotesStage()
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
