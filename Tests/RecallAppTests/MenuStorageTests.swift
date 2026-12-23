import Foundation
import RecallCore
import Testing

@testable import RecallApp

private let low = "Visual record: stopped (low disk space, video resumes at 6 GB free)"
private let unknown =
    "Visual record: stopped (cannot check disk space, video resumes after confirming 6 GB free)"

private func recording(_ line: String) -> MenuState {
    var state = MenuState()
    state.isDatabaseOpen = true
    state.lastTick = .recording
    state.lastScreenText = Date()
    state.sourceLines = [line + ", disk space gap from private detail"]
    return state
}

@Test(arguments: [low, unknown])
func videoStorageHoldExplainsThePauseAndOpensStorage(_ line: String) {
    var state = recording(line)
    let title = line == low ? "Video Paused • Low Disk Space" : "Video Paused • Disk Space Unknown"
    let action = MenuButton(title: "Review Storage…", action: .settings(.storage))
    let entries = MenuModel.entries(for: state)
    #expect(entries.first == .info(title))
    #expect(entries.contains(.button(action)))
    #expect(state.savedAges(at: Date()) == nil)
    let status = StatusIconModel(state: state)
    #expect(status.glyph == .recording)
    #expect(status.tooltip.contains("Screen video is paused"))
    #expect(status.tooltip.contains("Check Settings → Storage."))
    #expect(!status.tooltip.contains("private detail"))

    state.sourceLines = ["Visual record: recording, disk space gap from yesterday"]
    #expect(state.menuWarning == nil)
    #expect(state.menuStatus == "Recording")
    #expect(StatusIconModel(state: state).tooltip == "Recall is recording.")
}

@Test func anOldVideoSpaceProblemDoesNotOverrideUserChoicesOrRecovery() {
    var state = recording(low)
    state.control.paused = true
    #expect(state.videoStorageIssue == nil)
    state.control.paused = false
    state.control.visualRecordEnabled = false
    #expect(state.videoStorageIssue == nil)
    state.control.visualRecordEnabled = true
    state.isAsleep = true
    #expect(state.videoStorageIssue == nil)
    state.isAsleep = false
    state.isAway = true
    #expect(state.videoStorageIssue == nil)
    state.isAway = false
    state.sourceLines.append("Audio: mic needs Microphone permission")
    // Two active problems need Diagnostics. Once video resumes only permission remains.
    #expect(state.videoStorageIssue == nil)
    #expect(state.menuWarning?.action == .settings(.diagnostics))
    #expect(state.menuStatus == "Recording Limited")
    state.sourceLines[0] = "Visual record: recording, disk space gap from yesterday"
    #expect(state.videoStorageIssue == nil)
    #expect(state.menuWarning?.action == .settings(.permissions))
    #expect(state.menuStatus == "Microphone Access Needed")
    state.backupRemovalPending = true
    #expect(state.menuWarning?.action == .settings(.diagnostics))
    #expect(state.menuWarning?.title == "Deletion Incomplete…")
}
