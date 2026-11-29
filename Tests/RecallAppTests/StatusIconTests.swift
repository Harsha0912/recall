import Foundation
import RecallCore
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
    #expect(Set(icons.map(\.symbolName)).count == icons.count)
    #expect(icons[1].symbolName == "record.circle")
    #expect(icons[2].symbolName == "pause.circle")
    #expect(icons[5].tooltip == "Recall stopped: disk full")
}

@Test func callModeAddsAMarkAndSaysSo() {
    let off = icon { $0.lastTick = .recording }
    let on = icon {
        $0.lastTick = .recording
        $0.control.callMode = true
    }
    #expect(!off.showsCallMark)
    #expect(on.showsCallMark)
    #expect(on.symbolName == off.symbolName)
    #expect(on.tooltip == "Recall is recording. Call mode is on: system audio records too.")
}

@Test func aTimedPauseSaysWhenItEnds() {
    let end = Date(timeIntervalSince1970: 1_800_000_000)
    let paused = icon {
        $0.control.paused = true
        $0.pausedUntil = end
    }
    #expect(paused.tooltip == "Recall is paused until \(MenuState.time(end)).")
}
