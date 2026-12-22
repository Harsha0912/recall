import Foundation
import RecallCore
import Testing

@testable import RecallApp

@Test func thePausedMenuSaysWhenARecorderHasNotClosed() {
    var state = MenuState()
    state.control = RecordingState(paused: true)
    state.isDatabaseOpen = true
    #expect(state.menuStatus == "Paused")
    #expect(state.appStatus.message == nil)

    state.isPausing = true
    #expect(state.menuStatus == "Pausing…")
    #expect(state.appStatus.message == "Pausing")

    state.stillClosing = ["Audio", "Visual record"]
    #expect(state.menuStatus == "Pausing • Still Closing a Recorder")
    let note = "Still closing: Sound recording, Visual record. Nothing new is saved."
    #expect(state.stateLine == "Pausing. " + note)
    #expect(state.appStatus.message == note)

    state.control = RecordingState()
    state.lastTick = .recording
    #expect(state.stateLine == "Recording")
    #expect(state.appStatus.message == nil)
}

@Test(arguments: [
    "Audio: not answering after 10 s", "Visual record: not answering after 10 s",
    "Screen text: stop still running after 10 s", "Visual record: stop still running after 10 s",
    "Screen text: not answering", "Audio: mic not answering, system off, 0 clips saved",
])
func theMenuSaysRecordingIsLimitedWhenARecorderDoesNotAnswer(line: String) {
    var state = MenuState()
    state.control = RecordingState(callMode: true)
    state.isDatabaseOpen = true
    state.lastTick = .recording
    #expect(state.menuStatus == "Recording")
    state.sourceLines = [line]
    #expect(state.menuStatus == "Recording Limited")
}
