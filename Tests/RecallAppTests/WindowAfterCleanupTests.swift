import AppKit
import Foundation
import RecallKit
import Testing

@testable import RecallApp

@MainActor
private final class Stage {
    let fixture: PanelSearchFixture
    let panel = SearchPanelController()
    var time: TimeInterval = 100
    var typing = SearchTyping.none
    var hasKeys = false
    var windows: [NSWindow] = []

    init() throws {
        fixture = try PanelSearchFixture()
        panel.present = { _ in }
        panel.restore = { _ in Issue.record("A cleanup must not switch apps") }
        panel.clock = { [unowned self] in self.time }
        panel.typing = { [unowned self] _ in self.typing }
        panel.hasKeys = { [unowned self] _ in self.hasKeys }
        panel.ownWindows = { [unowned self] in self.windows }
    }

    func open() throws -> SearchPanelModel {
        var state = MenuState()
        state.isDatabaseOpen = true
        panel.show(search: fixture.search, state: state) { _ in true }
        return try #require(panel.model)
    }

    func cleanUp() { panel.closeAfterCleanup(checkingEvery: .milliseconds(5)) }

    func pause() async throws { try await Task.sleep(for: .milliseconds(80)) }

    func close() {
        panel.dismiss()
        fixture.clean()
    }
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aCleanupClosesTheWindowAndKeepsTheSearchWords() async throws {
    let stage = try Stage()
    defer { stage.close() }
    let model = try stage.open()
    stage.panel.keepOpen.on = true
    model.request.query = "walrus"
    stage.cleanUp()
    await stage.panel.cleanupClose?.value
    #expect(stage.panel.model == nil && stage.panel.window == nil)
    let again = try stage.open()
    #expect(again !== model && again.request.query == "walrus" && again.items.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aCleanupWaitsForSomeoneTypingASearchAndThenCloses() async throws {
    let stage = try Stage()
    defer { stage.close() }
    let model = try stage.open()
    stage.typing = .text("w")
    stage.cleanUp()
    for word in ["wa", "wal", "walr", "walru", "walrus"] {
        stage.typing = .text(word)
        stage.time += 2
        try await stage.pause()
        #expect(stage.panel.model === model)
    }
    stage.time += CleanupWait.typingPause
    await stage.panel.cleanupClose?.value
    #expect(stage.panel.model == nil)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aCleanupLeavesSettingsOpenUntilTheSearchIsBack() async throws {
    let stage = try Stage()
    defer { stage.close() }
    let model = try stage.open()
    let settings = SettingsModel(
        dataDirectory: stage.fixture.context.dataDirectory,
        usage: { nil },
        handle: { _ in }
    )
    model.showSettings(settings, starting: false)
    stage.typing = .text("")
    stage.cleanUp()
    try await stage.pause()
    #expect(stage.panel.model === model && model.settings != nil)
    model.returnToSearch()
    await stage.panel.cleanupClose?.value
    #expect(stage.panel.model == nil)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aWindowOpenedAfterTheCleanupStaysOpen() async throws {
    let stage = try Stage()
    defer { stage.close() }
    _ = try stage.open()
    stage.typing = .text("walrus")
    stage.cleanUp()
    stage.panel.dismiss()
    let again = try stage.open()
    await stage.panel.cleanupClose?.value
    #expect(stage.panel.model === again)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aCleanupNeverTouchesANoteBeingTyped() async throws {
    let stage = try Stage()
    defer { stage.close() }
    let fixture = stage.fixture
    let end = fixture.start.addingTimeInterval(20)
    let notes = MeetingNotesWindow()
    notes.show(
        context: fixture.context,
        start: fixture.start,
        end: end,
        noticed: nil,
        app: .teams,
        microphoneOnly: false,
        soundLost: false,
        soundCameLate: false,
        isIncomplete: { false },
        canAccess: { true }
    )
    defer { notes.close() }
    let draft = try #require(notes.model)
    draft.editNotes("Half a sen")
    let window = try #require(notes.window)
    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
    editor.string = "Half a sen"
    window.contentView?.addSubview(editor)
    try #require(window.makeFirstResponder(editor))
    editor.setSelectedRange(NSRange(location: 0, length: 10))
    _ = try stage.open()
    stage.hasKeys = true
    stage.windows = [window]

    stage.cleanUp()
    await stage.panel.cleanupClose?.value

    #expect(stage.panel.model == nil)
    #expect(notes.model === draft && draft.draft.notes == "Half a sen")
    #expect(notes.window === window && window.isVisible)
    #expect(window.firstResponder !== editor && editor.string == "Half a sen")
}

@MainActor @Test func aSearchFieldThatIsBeingTypedInIsNoticed() throws {
    let panel = SearchPanelController()
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 200, height: 80),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
    window.contentView?.addSubview(editor)
    #expect(panel.typing(window) == .none)
    try #require(window.makeFirstResponder(editor))
    editor.string = "wal"
    #expect(panel.typing(window) == .text("wal"))
    editor.setMarkedText(
        "rus",
        selectedRange: NSRange(location: 3, length: 0),
        replacementRange: NSRange(location: 3, length: 0)
    )
    #expect(panel.typing(window) == .composing("walrus"))
    editor.isEditable = false
    #expect(panel.typing(window) == .none)
}
