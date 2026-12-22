import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallApp

private func stopped(_ part: QuietStop.Part) -> MenuState {
    var state = MenuState()
    state.isDatabaseOpen = true
    state.lastTick = .recording
    state.sourceLines = ["Screen text: recording, 3 moments", "Audio: mic recording"]
    state.quietStop = QuietStop(part: part, since: Date(timeIntervalSince1970: 1_800_000_000))
    return state
}

@Test func theMenuIconAndStatusSayWhenRecallStoppedLooking() throws {
    let state = stopped(.looking)
    let message = try #require(state.quietStop?.message)
    #expect(state.menuStatus == "Not Reading the Screen")
    #expect(state.menuWarning?.title == "Review Diagnostics…")
    #expect(StatusIconModel(state: state).glyph == .error)
    #expect(StatusIconModel(state: state).tooltip == message + ".")
    #expect(state.appStatus.state == .recording)
    #expect(state.appStatus.message == message)
    #expect(SettingsSection.diagnostics.entries(for: state).contains(.info(message + ".")))
    #expect(stopped(.pictures).menuStatus == "Recording Limited")
    #expect(stopped(.answering).menuStatus == "Recording Limited")
}

@Test func aQuietStopIsNeverShownWhilePausedLockedOrAsleep() {
    var paused = stopped(.looking)
    paused.control.paused = true
    var locked = stopped(.looking)
    locked.isAway = true
    var asleep = stopped(.looking)
    asleep.isAsleep = true
    for state in [paused, locked, asleep] {
        #expect(state.shownQuietStop == nil)
        #expect(state.expectedWork == QuietWatch.Expected())
        #expect(StatusIconModel(state: state).glyph != .error)
        #expect(state.appStatus.message?.contains("looked") != true)
    }
}

@Test func aMissingPermissionThatIsAlreadyShownExpectsNoPictures() {
    var state = stopped(.pictures)
    state.quietStop = nil
    #expect(state.expectedWork == QuietWatch.Expected(text: true, pictures: true))
    state.sourceLines.append("Visual record: stopped (needs Screen Recording permission)")
    #expect(state.expectedWork == QuietWatch.Expected(text: true, pictures: false))
    state.control.visualRecordEnabled = false
    #expect(state.expectedWork == QuietWatch.Expected(text: true, pictures: false))
    state.lastTick = .needsPermission
    #expect(state.expectedWork == QuietWatch.Expected())
}
