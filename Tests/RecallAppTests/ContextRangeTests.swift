import Foundation
import Testing

@testable import RecallApp

@Test func contextRangeRequiresTwoCompleteCleanTaps() {
    var gesture = ContextRangeGesture()
    #expect(gesture.receive(.fnDown(1)) == false)
    #expect(gesture.receive(.fnUp(1.1)) == false)
    #expect(gesture.receive(.fnDown(1.3)) == false)
    #expect(gesture.receive(.fnUp(1.4)) == true)
    #expect(gesture.receive(.fnDown(1.6)) == false)
    #expect(gesture.receive(.fnUp(1.7)) == false)
}

@Test func contextRangeRejectsChordsRepeatsLongPressAndExpiredTaps() {
    for interruption in [ContextRangeGesture.Input.interrupted, .fnDown(1.05)] {
        var gesture = ContextRangeGesture()
        #expect(gesture.receive(.fnDown(1)) == false)
        #expect(gesture.receive(interruption) == false)
        #expect(gesture.receive(.fnUp(1.1)) == false)
        #expect(gesture.receive(.fnDown(1.3)) == false)
        #expect(gesture.receive(.fnUp(1.4)) == false)
    }
    var gesture = ContextRangeGesture()
    #expect(gesture.receive(.fnDown(1)) == false)
    #expect(gesture.receive(.fnUp(2)) == false)
    #expect(gesture.receive(.fnDown(2.2)) == false)
    #expect(gesture.receive(.fnUp(2.3)) == false)
    #expect(gesture.receive(.fnDown(4)) == false)
    #expect(gesture.receive(.fnUp(4.1)) == false)
    gesture.reset()
    #expect(gesture.receive(.fnDown(5)) == false)
    #expect(gesture.receive(.fnUp(4)) == false)
}

@Test func contextRangeCopiesAbsoluteBoundsAcrossMidnight() throws {
    var state = ContextRangeState()
    let formatter = ISO8601DateFormatter()
    let start = try #require(formatter.date(from: "2026-12-19T23:59:50Z"))
    let end = start.addingTimeInterval(30)
    #expect(state.toggle(at: start, available: true) == nil)
    #expect(state.phase == .disabled)
    state.setEnabled(true)
    #expect(state.toggle(at: start, available: true) == nil)
    #expect(state.phase == .marking(start))
    #expect(
        state.toggle(at: end, available: true)
            == "$recall-context from 2026-12-19T23:59:50.000Z to 2026-12-20T00:00:20.000Z"
    )
    #expect(state.phase == .idle)
}

@Test func contextRangeUnavailableCancelAndDisableDiscardBounds() {
    for action in 0..<3 {
        var state = ContextRangeState()
        let start = Date(timeIntervalSince1970: 100)
        state.setEnabled(true)
        #expect(state.toggle(at: start, available: true) == nil)
        switch action {
        case 0: #expect(state.toggle(at: start.addingTimeInterval(5), available: false) == nil)
        case 1: state.cancel()
        default: state.setEnabled(false); state.setEnabled(true)
        }
        #expect(state.phase == .idle)
        #expect(state.toggle(at: start.addingTimeInterval(10), available: true) == nil)
        #expect(state.phase == .marking(start.addingTimeInterval(10)))
    }
}

@Test func contextRangeRejectsBackwardsWallClock() {
    var state = ContextRangeState()
    state.setEnabled(true)
    let date = Date(timeIntervalSince1970: 100)
    #expect(state.toggle(at: date, available: true) == nil)
    #expect(state.toggle(at: date.addingTimeInterval(-1), available: true) == nil)
    #expect(state.phase == .idle)
}

@MainActor
private final class ContextRangeTestInput: ContextRangeInput {
    var starts = 0
    var stops = 0
    var deliver: (@MainActor (ContextRangeGesture.Input) -> Void)?

    func start(_ deliver: @escaping @MainActor (ContextRangeGesture.Input) -> Void) -> String {
        starts += 1
        self.deliver = deliver
        return "Synthetic input"
    }

    func stop() {
        stops += 1
        deliver = nil
    }

    func doubleTap(at time: TimeInterval) {
        deliver?(.fnDown(time))
        deliver?(.fnUp(time + 0.1))
        deliver?(.fnDown(time + 0.3))
        deliver?(.fnUp(time + 0.4))
    }
}

@MainActor
@Test func contextRangeControllerIsInertUntilEnabledAndCopiesOnlyOnFinish() {
    let input = ContextRangeTestInput()
    var date = Date(timeIntervalSince1970: 100)
    var elapsed = 0.0
    var eligible = true
    var commands: [String] = []
    let controller = ContextRangeController(
        input: input,
        availability: { eligible },
        now: { date },
        uptime: { elapsed },
        copy: {
            commands.append($0); return true
        }
    )
    #expect(input.starts == 0)
    controller.toggle()
    #expect(commands.isEmpty)
    #expect(!controller.active)
    controller.setEnabled(true)
    elapsed = 1.4
    input.doubleTap(at: 1)
    #expect(controller.active)
    #expect(commands.isEmpty)
    date = date.addingTimeInterval(10)
    elapsed = 11.4
    input.doubleTap(at: 11)
    #expect(!controller.active)
    #expect(
        commands == ["$recall-context from 1970-01-01T00:01:40.000Z to 1970-01-01T00:01:50.000Z"]
    )
    controller.toggle()
    #expect(controller.active)
    eligible = false
    controller.refreshAvailability()
    #expect(!controller.active)
    controller.toggle()
    #expect(commands.count == 1)
    controller.shutdown()
    #expect(!controller.enabled)
    #expect(input.deliver == nil)
}

@MainActor
@Test func contextRangeManualFallbackAndClipboardFailureAreVisible() {
    let input = ContextRangeTestInput()
    var date = Date(timeIntervalSince1970: 100)
    let controller = ContextRangeController(
        input: input,
        availability: { true },
        now: { date },
        copy: { _ in false }
    )
    controller.setEnabled(true)
    controller.toggle()
    date = date.addingTimeInterval(1)
    controller.toggle()
    #expect(controller.result?.contains("Could not copy") == true)
    #expect(!controller.active)
    controller.toggle()
    controller.cancel()
    #expect(!controller.active)
    #expect(controller.result == nil)
}

@MainActor
@Test func contextRangeIgnoresOrdinaryInputWithoutProbingTheSession() {
    let input = ContextRangeTestInput()
    var probes = 0
    var elapsed = 0.0
    var copies = 0
    let controller = ContextRangeController(
        input: input,
        availability: {
            probes += 1; return true
        },
        uptime: { elapsed },
        copy: { _ in
            copies += 1; return true
        }
    )
    #expect(controller.menu == .off)
    controller.setEnabled(true)
    #expect(controller.menu == .ready)
    elapsed = 1.4
    input.deliver?(.fnDown(1))
    let before = probes
    for _ in 0..<1000 { input.deliver?(.interrupted) }
    #expect(probes == before)
    input.deliver?(.fnUp(1.1))
    input.deliver?(.fnDown(1.3))
    input.deliver?(.fnUp(1.4))
    #expect(controller.menu == .ready)
    controller.suspend()
    controller.refreshAvailability()
    elapsed = 2.4
    input.doubleTap(at: 2)
    #expect(controller.menu == .marking)
    controller.suspend()
    #expect(controller.menu == .off)
    controller.refreshAvailability()
    #expect(controller.menu == .ready)
    elapsed = 3.4
    input.doubleTap(at: 3)
    #expect(controller.menu == .marking)
    #expect(copies == 0)
    controller.setEnabled(false)
    #expect(controller.menu == .off)
    #expect(input.deliver == nil)
}

@Test func contextRangeMenuOnlyOffersActionsForTheCurrentPhase() {
    var state = MenuState()
    state.lastTick = .recording
    state.isDatabaseOpen = true
    func actions(_ state: MenuState) -> [MenuAction] {
        MenuModel.entries(for: state).compactMap { entry in
            guard case .button(let button) = entry else { return nil }
            switch button.action {
            case .beginContextRange, .copyContextRange, .cancelContextRange: return button.action
            default: return nil
            }
        }
    }
    #expect(actions(state).isEmpty)
    state.contextRange = .ready
    #expect(actions(state) == [.beginContextRange])
    state.contextRange = .marking
    #expect(actions(state) == [.copyContextRange, .cancelContextRange])
    state.control.paused = true
    #expect(actions(state).isEmpty)
    state.control.paused = false
    state.isAway = true
    #expect(actions(state).isEmpty)
}

@MainActor
@Test func contextRangeUsesTheFinalReleaseEvenWhenBothEventsArriveLate() {
    let input = ContextRangeTestInput()
    var elapsed = 0.0
    var commands: [String] = []
    let controller = ContextRangeController(
        input: input,
        availability: { true },
        now: { Date(timeIntervalSince1970: 120) },
        uptime: { elapsed },
        copy: {
            commands.append($0); return true
        }
    )
    controller.setEnabled(true)
    elapsed = 20
    input.doubleTap(at: 1.6)
    input.doubleTap(at: 9.6)
    #expect(
        commands == ["$recall-context from 1970-01-01T00:01:42.000Z to 1970-01-01T00:01:50.000Z"]
    )
}

@MainActor
@Test func contextRangeNeverMonitorsAnIneligibleSessionOrReplaysStaleCallbacks() {
    let input = ContextRangeTestInput()
    var eligible = false
    var elapsed = 0.0
    let controller = ContextRangeController(
        input: input,
        availability: { eligible },
        uptime: { elapsed },
        copy: { _ in false }
    )
    controller.setEnabled(true)
    #expect(input.starts == 0)
    eligible = true
    controller.refreshAvailability()
    let stale = input.deliver
    #expect(input.starts == 1)
    eligible = false
    controller.refreshAvailability()
    #expect(input.stops == 1)
    #expect(input.deliver == nil)
    elapsed = 5
    eligible = true
    controller.refreshAvailability()
    controller.refreshAvailability()
    #expect(input.starts == 2)
    elapsed = 8
    stale?(.fnDown(6)); stale?(.fnUp(6.1)); stale?(.fnDown(6.3)); stale?(.fnUp(6.4))
    input.doubleTap(at: 2)
    #expect(!controller.active)
    input.doubleTap(at: 7)
    #expect(controller.active)
    controller.suspend()
    #expect(input.deliver == nil)
}
