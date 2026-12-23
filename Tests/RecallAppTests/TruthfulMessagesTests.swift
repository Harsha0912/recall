import Foundation
import RecallCore
import Testing

@testable import RecallApp

private func recording(_ lines: String..., callMode: Bool = false) -> MenuState {
    var state = MenuState()
    state.isDatabaseOpen = true
    state.lastTick = .recording
    state.control.callMode = callMode
    state.sourceLines = lines
    return state
}

private func words(_ entries: [MenuEntry]) -> [String] {
    entries.compactMap {
        if case .info(let text) = $0 { return text }
        return nil
    }
}

private func opensPermissions(_ entries: [MenuEntry]) -> Bool {
    entries.contains {
        if case .button(let button) = $0 { return button.action == .settings(.permissions) }
        return false
    }
}

@Test(arguments: [
    "waiting to retry (synthetic)", "not answering", "saving nothing (no system audio arrived)",
    "recording, last save failed: synthetic",
])
func theFirstLineNeverSaysAllIsWellWhileACallIsNotSaved(_ system: String) {
    var state = recording("Audio: mic recording, system \(system)", callMode: true)
    #expect(words(MenuModel.entries(for: state)) == ["Recording Limited"])
    state.backupRemovalPending = true
    #expect(state.menuStatus == "Recording Limited")
    #expect(state.menuWarning?.title == "Deletion Incomplete…")
    state.backupRemovalPending = false
    state.sourceLines = ["Audio: mic recording, system off"]
    #expect(state.menuStatus == "Recording")
    state.sourceLines = ["Audio: mic recording, system \(system)"]
    state.control.callMode = false
    #expect(state.menuStatus == "Recording")
}
