import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallApp

private func icon(_ change: (inout MenuState) -> Void) -> StatusIconModel {
    var state = MenuState()
    change(&state)
    return StatusIconModel(state: state)
}

@Test func everyStateHasItsOwnShape() {
    let icons = [
        icon { _ in },
        icon { $0.lastTick = .recording },
        icon { $0.control.paused = true },
        icon { $0.isAway = true },
        icon { $0.lastTick = .needsPermission },
        icon { $0.lastTick = .failed("disk full") },
    ]
    #expect(Set(icons.map(\.glyph)).count == icons.count)
    #expect(icons[1].glyph == .recording)
    #expect(icons[2].glyph == .paused)
    #expect(
        icons[5].tooltip
            == "Recall couldn’t save the screen’s text: something went wrong. Check Settings → Status."
    )
}

@Test(arguments: [
    "Audio: mic waiting to retry (private detail), system recording",
    "Audio: mic recording, last save failed: private detail, system recording",
    "Visual record: stopped (private detail)",
])
func recordingIconAnnouncesLimitedCaptureUntilRecovery(line: String) {
    var state = MenuState()
    state.lastTick = .recording
    state.sourceLines = [line]
    let limited = StatusIconModel(state: state)
    #expect(state.menuStatus == "Recording Limited")
    #expect(limited.glyph == .recording)
    #expect(limited.tooltip == "Recall recording is limited.")

    state.control.callMode = true
    let call = StatusIconModel(state: state)
    #expect(call.showsCallMark)
    #expect(call.tooltip == "Recall recording is limited. Call mode is on.")
    state.control.paused = true
    #expect(StatusIconModel(state: state).tooltip == "Recall is paused. Call mode is on.")

    state.control.paused = false
    state.sourceLines = ["Audio: mic recording, system recording", "Visual record: recording"]
    #expect(StatusIconModel(state: state).tooltip == "Recall is recording. Call mode is on.")
}

@Test func recordingIconPrioritizesPermissionsAndKeepsSystemAudioWarnings() {
    let status = icon {
        $0.lastTick = .recording
        $0.control.callMode = true
        $0.sourceLines = [
            "Audio: mic needs Microphone permission, system waiting to retry (private detail)",
            "Visual record: stopped (private detail)",
        ]
    }
    #expect(
        status.tooltip.hasPrefix(
            "Microphone Access Needed. System audio needs attention. Check Settings → "
        )
    )
}

@Test func aLostScreenVideoChoiceShowsWhileRecallRecords() throws {
    func lost(_ saved: String) throws -> MenuState {
        var state = MenuState()
        state.lastTick = .recording
        state.control = try JSONDecoder().decode(RecordingState.self, from: Data(saved.utf8))
        return state
    }
    let off = "creen video and the microphone are off because your saved choices were lost."
    var recording = try lost(#"{"paused": false}"#)
    #expect(recording.lostChoiceNotice != nil)
    #expect(StatusIconModel(state: recording).glyph == .needsPermission)
    #expect(StatusIconModel(state: recording).tooltip.hasPrefix("Recall is recording. S" + off))
    recording.control.visualRecordEnabled = false
    #expect(recording.lostChoiceNotice != nil)
    #expect(StatusIconModel(state: recording).glyph == .needsPermission)
    #expect(
        StatusIconModel(state: recording).tooltip
            == "Recall is recording. The microphone is off because your saved choice was lost."
    )
    recording.control.microphoneEnabled = false
    #expect(recording.lostChoiceNotice == nil)
    #expect(StatusIconModel(state: recording).glyph == .recording)
    #expect(StatusIconModel(state: recording).tooltip == "Recall is recording.")
    for saved in [#"{"paused": true}"#, "{}"] {
        let icon = StatusIconModel(state: try lost(saved))
        #expect(icon.glyph == .paused)
        #expect(icon.tooltip.contains(off))
    }
}

@MainActor @Test func aLostScreenVideoChoiceCanBeKeptOffWithoutTurningItOn() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-keep-off-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let control = RecordingControl(dataDirectory: folder)
    try Data(#"{"paused": false}"#.utf8).write(to: control.fileURL)
    let controller = AppController(control: control)
    func offersIt() -> Bool {
        SettingsSection.recording.entries(for: controller.state).contains {
            guard case .button(let button) = $0 else { return false }
            return button.action == .control(.keepVisualRecordOff)
        }
    }
    #expect(offersIt())
    try controller.perform(.keepVisualRecordOff)
    let saved = try JSONDecoder().decode(
        RecordingState.self,
        from: Data(contentsOf: control.fileURL)
    )
    #expect(!saved.visualRecordEnabled && !saved.videoIsUnknown && !saved.paused)
    #expect(saved.microphoneIsUnknown && controller.state.lostChoiceNotice != nil)
    #expect(!offersIt())
    try controller.perform(.keepMicrophoneOff)
    #expect(controller.state.lostChoiceNotice == nil)
    #expect(try !control.read().microphoneEnabled && !control.read().visualRecordEnabled)
}

@Test func callModeAddsAMarkAndSaysSo() {
    let off = icon { $0.lastTick = .recording }
    let on = icon {
        $0.lastTick = .recording
        $0.control.callMode = true
    }
    #expect(!off.showsCallMark)
    #expect(on.showsCallMark)
    #expect(on.glyph == off.glyph)
    #expect(on.tooltip == "Recall is recording. Call mode is on.")
}

@Test func aTimedPauseSaysWhenItEnds() {
    let end = Date(timeIntervalSince1970: 1_800_000_000)
    let paused = icon {
        $0.control.paused = true
        $0.pausedUntil = end
    }
    #expect(paused.tooltip == "Recall is paused until \(MenuState.time(end)).")
}

@Test func sleepOverridesRecordingUntilTheMacWakes() {
    var state = MenuState()
    state.lastTick = .recording
    state.control.callMode = true
    state.isAsleep = true
    #expect(state.stateLine.contains("asleep"))
    #expect(state.appStatus.state == .paused)
    #expect(state.appStatus.message == "Mac asleep")
    let icon = StatusIconModel(state: state)
    #expect(icon.glyph == .paused)
    #expect(icon.tooltip.contains("asleep"))
    #expect(!icon.showsCallMark)

    state.isAsleep = false
    #expect(state.phase == .recording)
    #expect(StatusIconModel(state: state).showsCallMark)
    state.isAway = true
    state.isAsleep = true
    #expect(state.phase == .asleep)
    state.isAsleep = false
    #expect(state.phase == .away)
}

@MainActor
@Test(arguments: [
    "Audio: mic recording, system off, 2 clips saved",
    "Audio: system needs Screen Recording permission",
    "Audio: failed to start: private detail",
    "Audio: mic off, system waiting to retry (private detail)",
    "Audio: system saving nothing (private detail)",
    "Audio: mic recording, system recording (silenced: private detail)",
    "Audio: system recording, last save failed: private detail",
])
func limitedSystemAudioWarnsWithoutExposingSourceDetails(line: String) {
    var state = MenuState()
    state.lastTick = .recording
    state.control.callMode = true
    state.sourceLines = [line]
    let panel = SearchPanelModel()
    panel.request.query = "unchanged"
    panel.shortcutIssue = "Shortcut unavailable"
    panel.update(state, search: nil)
    let icon = StatusIconModel(state: state)
    #expect(icon.showsCallMark)
    #expect(icon.tooltip.contains("Check Settings → Status."))
    #expect(!icon.tooltip.contains("private detail"))
    #expect(panel.systemAudioWarning?.contains("Check Settings") == true)
    #expect(panel.systemAudioWarning?.contains("private detail") == false)
    state.sourceLines = ["Audio: mic off, system recording, 2 clips saved"]
    panel.update(state, search: nil)
    #expect(panel.systemAudioWarning == nil)
    #expect(panel.request.query == "unchanged")
    #expect(panel.focus == 0)
    #expect(panel.shortcutIssue == "Shortcut unavailable")
}

@MainActor @Test func recentWindowAudioWarningRespectsRecordingState() {
    var state = MenuState()
    state.lastTick = .recording
    state.sourceLines = [
        "Audio: mic recording, system recording, 2 clips saved",
        "  Recent window privacy check. Some system audio may still be omitted.",
    ]
    let panel = SearchPanelModel()
    panel.update(state, search: nil)
    #expect(panel.systemAudioWarning == nil)
    state.control.callMode = true
    panel.update(state, search: nil)
    #expect(panel.systemAudioWarning?.contains("may be limited") == true)
    for index in 0...2 {
        state.control.paused = index == 0
        state.isAsleep = index == 1
        state.isAway = index == 2
        panel.update(state, search: nil)
        #expect(panel.systemAudioWarning == nil)
        #expect(!StatusIconModel(state: state).tooltip.contains("Check Settings"))
    }
    state.isAway = false
    state.sourceLines = ["Audio: mic waiting to retry (private detail), system recording"]
    panel.update(state, search: nil)
    #expect(panel.systemAudioWarning == nil)
}

@MainActor @Test func screenPermissionGapKeepsExplicitAudioFailuresVisible() {
    var state = MenuState()
    state.control.callMode = true
    state.lastTick = .needsPermission
    let panel = SearchPanelModel()
    panel.update(state, search: nil)
    #expect(panel.systemAudioWarning == nil)
    state.sourceLines = ["Audio: mic recording, system waiting to retry (private detail)"]
    panel.update(state, search: nil)
    let icon = StatusIconModel(state: state)
    #expect(icon.glyph == .needsPermission)
    #expect(icon.tooltip.contains("Accessibility"))
    #expect(icon.tooltip.contains("Check Settings"))
    #expect(!icon.tooltip.contains("private detail"))
    #expect(panel.systemAudioWarning?.contains("Check Settings") == true)
    state.lastTick = nil
    panel.update(state, search: nil)
    #expect(panel.systemAudioWarning == nil)
    state.lastTick = .failed("stopped")
    panel.update(state, search: nil)
    #expect(panel.systemAudioWarning == nil)
    state.lastTick = .needsPermission
    state.control.isAway = true
    panel.update(state, search: nil)
    #expect(panel.systemAudioWarning == nil)
}

@Test func oneFailedReadIsNotCalledAStop() {
    var state = MenuState()
    state.isDatabaseOpen = true
    state.lastTick = .failed("Synthetic failure")
    #expect(!StatusIconModel(state: state).tooltip.contains("Recall stopped"))
    state.openFailure = "Synthetic failure"
    #expect(StatusIconModel(state: state).tooltip.hasPrefix("Recall stopped: "))
    state.openFailure = nil
    state.quitCleanupPending = true
    #expect(StatusIconModel(state: state).tooltip.hasPrefix("Recall stopped: "))
}
