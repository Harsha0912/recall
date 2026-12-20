import AppKit
import Foundation
import RecallKit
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

@Test func contextRangeSingleTapRequiresOneCleanPressAndRelease() {
    let invalid: [[ContextRangeGesture.Input]] = [
        [.fnUp(1)],
        [.fnDown(1), .fnUp(1.01)],
        [.fnDown(1), .fnUp(1.5)],
        [.fnDown(1), .fnUp(0.9)],
        [.fnDown(1), .interrupted, .fnUp(1.1)],
        [.fnDown(1), .interrupted, .fnDown(1.1), .fnUp(1.2)],
        [.modifiedFn(pressed: true), .interrupted, .fnDown(1.1), .fnUp(1.2)],
        [.fnDown(1), .interrupted, .modifiedFn(pressed: false)],
        [.fnDown(1), .fnDown(1.05), .fnDown(1.1), .fnUp(1.2)],
    ]
    for sequence in invalid {
        var gesture = ContextRangeGesture(mode: .singleTap)
        for event in sequence { #expect(gesture.receive(event) == false) }
        #expect(!gesture.pending)
        #expect(gesture.receive(.fnDown(2)) == false)
        #expect(gesture.receive(.fnUp(2.1)) == true)
        #expect(!gesture.pending)
    }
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
        state.toggle(at: end, available: true)?.command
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
    var installs = true
    var keysReleased = false
    var releaseChecks = 0
    var starts = 0
    var stops = 0
    var deliver: (@MainActor (ContextRangeGesture.Input) -> Void)?
    var lastAttempt: (@MainActor (ContextRangeGesture.Input) -> Void)?

    func keyboardIsClear() -> Bool {
        releaseChecks += 1
        return keysReleased
    }

    func start(_ deliver: @escaping @MainActor (ContextRangeGesture.Input) -> Void) -> Bool {
        starts += 1
        self.deliver = deliver
        lastAttempt = deliver
        return installs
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
@Test func contextRangeRejectsHeldKeysInEitherOrderWithoutReplacingTheClipboard() throws {
    let input = ContextRangeTestInput()
    var clock = 0.0
    var copies: [String] = []
    let marker = ContextRangeController(
        input: input,
        availability: { .ready },
        now: { Date(timeIntervalSince1970: clock) },
        uptime: { clock },
        copy: {
            copies.append($0); return true
        }
    )
    func key(_ type: NSEvent.EventType, code: UInt16 = 0, repeats: Bool = false) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: [],
                timestamp: clock,
                windowNumber: 0,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: repeats,
                keyCode: code
            )
        )
        input.deliver?(ContextRangeMacInput.input(event))
    }
    func tap(_ end: TimeInterval) {
        clock = end
        input.deliver?(.fnDown(end - 0.09))
        input.deliver?(.fnUp(end))
    }

    marker.setEnabled(true)
    try key(.keyDown)
    marker.setMode(.singleTap)
    tap(1)
    #expect(!marker.active)
    try key(.keyDown, repeats: true)
    try key(.keyDown, code: 1)
    try key(.keyUp)
    tap(2)
    #expect(!marker.active)
    try key(.keyUp, code: 1)
    tap(3)
    #expect(marker.active)
    try key(.keyDown)
    tap(4)
    try key(.keyUp)
    #expect(marker.active && copies.isEmpty)
    clock = 5
    input.deliver?(.fnDown(4.9))
    try key(.keyDown)
    try key(.keyUp)
    input.deliver?(.fnUp(5))
    #expect(marker.active && copies.isEmpty)
    tap(6)
    #expect(copies == ["$recall-context from 1970-01-01T00:00:03.000Z to 1970-01-01T00:00:06.000Z"])
    try key(.keyDown)
    marker.suspend()
    marker.refreshAvailability()
    tap(7)
    #expect(marker.active)
    marker.cancel()
    #expect(!marker.active && copies.count == 1)
}

@MainActor
@Test func contextRangeRecoversFromALostKeyUpOnlyAfterTheKeyboardIsClear() {
    for mode in [ContextRangeGesture.Mode.singleTap, .doubleTap] {
        let input = ContextRangeTestInput()
        var clock = 0.0
        var copies = 0
        let marker = ContextRangeController(
            input: input,
            availability: { .ready },
            now: { Date(timeIntervalSince1970: clock) },
            uptime: { clock },
            copy: { _ in
                copies += 1; return true
            }
        )
        marker.setMode(mode)
        marker.setEnabled(true)
        func tap(_ start: TimeInterval) {
            clock = start + 0.5
            if mode == .singleTap {
                input.deliver?(.fnDown(start))
                input.deliver?(.fnUp(start + 0.1))
            } else {
                input.doubleTap(at: start)
            }
        }
        tap(1)
        #expect(marker.active && input.releaseChecks == 0)
        input.deliver?(.otherKeyDown(repeating: false))
        tap(2)
        tap(3)
        #expect(marker.active && copies == 0)
        input.keysReleased = true
        clock = 4.1
        input.deliver?(.fnDown(4))
        input.deliver?(.fnUp(4.1))
        #expect(marker.active && copies == 0)
        let checks = input.releaseChecks
        #expect(checks == (mode == .singleTap ? 3 : 5))
        tap(5)
        #expect(!marker.active && copies == 1 && input.releaseChecks == checks)
    }
}

@MainActor
@Test func contextRangeMissedReleaseDoesNotAuthorizeQueuedTaps() {
    let input = ContextRangeTestInput()
    var clock = 0.0
    var copies = 0
    let marker = ContextRangeController(
        input: input,
        availability: { .ready },
        now: { Date(timeIntervalSince1970: clock) },
        uptime: { clock },
        copy: { _ in
            copies += 1; return true
        }
    )
    marker.setMode(.singleTap)
    marker.setEnabled(true)
    marker.toggle()
    input.deliver?(.otherKeyDown(repeating: false))
    clock = 5
    input.keysReleased = true
    input.doubleTap(at: 3)
    input.deliver?(.otherKeyUp)
    #expect(marker.active && copies == 0 && input.releaseChecks == 1)
    clock = 6
    input.deliver?(.fnDown(5.9))
    input.deliver?(.fnUp(6))
    #expect(!marker.active && copies == 1)
    clock = 8
    marker.toggle()
    input.deliver?(.fnDown(7.8))
    input.deliver?(.fnUp(7.9))
    #expect(marker.active && copies == 1)
}

@MainActor
@Test(arguments: [true, false])
func contextRangeCancelRejectsDelayedTaps(discard: Bool) {
    let input = ContextRangeTestInput()
    var clock = 0.0
    var copies: [String] = []
    var requests: [ClosedRange<Date>] = []
    let marker = ContextRangeController(
        input: input,
        availability: { .ready },
        now: { Date(timeIntervalSince1970: clock) },
        uptime: { clock },
        copy: {
            copies.append($0); return true
        }
    )
    marker.requestFrames = { bounds, _ in requests.append(bounds) }
    marker.setMode(.singleTap)
    marker.setEnabled(true)
    clock = 3
    input.deliver?(.fnDown(2))
    input.deliver?(.fnUp(2.1))
    #expect(marker.active)
    clock = 5
    if discard { marker.cancel() } else { marker.cancelMarking() }
    input.deliver?(.fnDown(4))
    input.deliver?(.fnUp(4.1))
    input.deliver?(.fnDown(4.95))
    clock = 5.1
    input.deliver?(.fnUp(5.1))
    #expect(!marker.active)
    clock = 8
    input.deliver?(.fnDown(5.9))
    input.deliver?(.fnUp(6))
    #expect(marker.active && copies.isEmpty && requests.isEmpty)
    input.deliver?(.fnDown(6.9))
    input.deliver?(.fnUp(7))
    #expect(copies == ["$recall-context from 1970-01-01T00:00:06.000Z to 1970-01-01T00:00:07.000Z"])
    #expect(requests == [Date(timeIntervalSince1970: 6)...Date(timeIntervalSince1970: 7)])
}

@MainActor
@Test func contextRangeRestoresOnlyTheGestureAndDefaultsToDoubleTap() {
    let input = ContextRangeTestInput()
    var saved: [String] = []
    @MainActor func make(_ value: String?) -> ContextRangeController {
        ContextRangeController(
            input: input,
            savedMode: value,
            saveMode: { saved.append($0) },
            availability: { .ready },
            copy: { _ in false }
        )
    }
    #expect(make("unknown").state.mode == .doubleTap)
    let initial = make(nil)
    #expect(initial.state.mode == .doubleTap)
    initial.setMode(.singleTap)
    #expect(input.starts == 0)
    initial.setEnabled(true)
    initial.toggle()
    initial.shutdown()
    #expect(saved == ["singleTap"])
    let restored = make(saved.last)
    #expect(restored.state.mode == .singleTap)
    #expect(!restored.enabled)
    #expect(input.starts == 1)
    #expect(input.deliver == nil)
    restored.setMode(.doubleTap)
    #expect(saved == ["singleTap", "doubleTap"])
}

@MainActor
@Test func contextRangeModeChangeRejectsPartialAndStaleInputAndKeepsActiveBounds() throws {
    let input = ContextRangeTestInput()
    var elapsed = 0.0
    var saved: [String] = []
    var commands: [String] = []
    let controller = ContextRangeController(
        input: input,
        saveMode: { saved.append($0) },
        availability: { .ready },
        now: { Date(timeIntervalSince1970: 100 + elapsed) },
        uptime: { elapsed },
        copy: {
            commands.append($0); return true
        }
    )
    controller.setEnabled(true)
    let stale = try #require(input.deliver)
    elapsed = 1.35
    stale(.fnDown(1))
    stale(.fnUp(1.1))
    stale(.fnDown(1.3))
    controller.setMode(.singleTap)
    #expect(!controller.state.pending)
    #expect(controller.guidance.contains("Tap Fn once"))
    elapsed = 5
    input.deliver?(.fnDown(1.36))
    input.deliver?(.fnUp(1.4))
    #expect(!controller.active)
    input.deliver?(.fnDown(1))
    input.deliver?(.fnUp(1.1))
    stale(.fnDown(2))
    stale(.fnUp(2.1))
    #expect(!controller.active)
    #expect(commands.isEmpty)
    input.deliver?(.fnDown(3))
    #expect(!controller.active)
    input.deliver?(.fnUp(3.125))
    #expect(controller.active)
    #expect(controller.guidance.contains("Tap Fn once"))
    controller.setMode(.doubleTap)
    #expect(controller.state.mode == .singleTap)
    #expect(saved == ["singleTap"])
    input.deliver?(.fnDown(4))
    #expect(commands.isEmpty)
    input.deliver?(.fnUp(4.125))
    #expect(!controller.active)
    #expect(
        commands == ["$recall-context from 1970-01-01T00:01:43.125Z to 1970-01-01T00:01:44.125Z"]
    )
}

@MainActor
@Test func contextRangeSingleTapRetryAndReleaseRecheckAvailability() {
    let input = ContextRangeTestInput()
    input.installs = false
    var readiness = ContextRangeAvailability.paused
    var elapsed = 0.0
    let controller = ContextRangeController(
        input: input,
        availability: { readiness },
        uptime: { elapsed },
        copy: { _ in
            Issue.record("Unexpected copy"); return false
        }
    )
    controller.setEnabled(true)
    controller.setMode(.singleTap)
    #expect(input.starts == 0)
    readiness = .ready
    controller.refreshAvailability()
    #expect(controller.canRetry)
    #expect(controller.retryTitle == "Retry Single-Tap Fn")
    input.installs = true
    controller.retryMonitoring()
    elapsed = 3
    input.deliver?(.fnDown(1))
    input.deliver?(.fnUp(1.1))
    #expect(controller.active)
    input.deliver?(.fnDown(2))
    readiness = .sessionUnavailable
    input.deliver?(.fnUp(2.1))
    #expect(controller.menu == .off)
    #expect(!controller.active)
    #expect(input.deliver == nil)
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
        availability: { eligible ? .ready : .sessionUnavailable },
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
    #expect(controller.guidance.contains("Stop and Copy"))
    #expect(commands.isEmpty)
    date = date.addingTimeInterval(10)
    elapsed = 11.4
    input.doubleTap(at: 11)
    #expect(!controller.active)
    #expect(
        commands == ["$recall-context from 1970-01-01T00:01:40.000Z to 1970-01-01T00:01:50.000Z"]
    )
    #expect(controller.result?.contains("Copied the $recall-context command") == true)
    controller.toggle()
    #expect(controller.active)
    #expect(controller.result == nil)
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
    input.installs = false
    var date = Date(timeIntervalSince1970: 100)
    let controller = ContextRangeController(
        input: input,
        availability: { .ready },
        now: { date },
        uptime: { 0 },
        copy: { _ in false }
    )
    controller.setEnabled(true)
    #expect(controller.menu == .ready)
    #expect(controller.canRetry)
    #expect(controller.guidance.contains("Start Marking"))
    controller.toggle()
    #expect(controller.menu == .marking)
    #expect(!controller.canRetry)
    #expect(controller.guidance.contains("Stop and Copy"))
    controller.retryMonitoring()
    #expect(input.starts == 1)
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
            probes += 1; return .ready
        },
        now: { Date(timeIntervalSince1970: 100) },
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
        MenuModel.entries(for: state, now: Date(timeIntervalSince1970: 100)).compactMap { entry in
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
    var frames: [ClosedRange<Date>] = []
    let input = ContextRangeTestInput()
    var elapsed = 0.0
    var commands: [String] = []
    let controller = ContextRangeController(
        input: input,
        availability: { .ready },
        now: { Date(timeIntervalSince1970: 120) },
        uptime: { elapsed },
        copy: {
            commands.append($0); return true
        }
    )
    controller.requestFrames = { bounds, _ in frames.append(bounds) }
    controller.setEnabled(true)
    elapsed = 20
    input.doubleTap(at: 1.6)
    input.doubleTap(at: 9.6)
    #expect(frames == [Date(timeIntervalSince1970: 102)...Date(timeIntervalSince1970: 110)])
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
        availability: { eligible ? .ready : .sessionUnavailable },
        now: { Date(timeIntervalSince1970: 100) },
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

@MainActor
@Test func contextRangeRequestsFramesAfterManualCopyAndRechecksPendingWork() async throws {
    var date = Date(timeIntervalSince1970: 100.125)
    var commands: [String] = []
    var available = true
    var sharing = VisualSharingState.on
    var recordingEvidence = true
    var requests: [ClosedRange<Date>] = []
    var wanted: (@Sendable () async -> Bool)?
    let controller = ContextRangeController(
        input: ContextRangeTestInput(),
        availability: { available ? .ready : .sessionUnavailable },
        now: { date },
        uptime: { 0 },
        copy: {
            commands.append($0); return true
        }
    )
    controller.requestFrames = { bounds, current in
        ContextRangeFrames.request(
            bounds,
            sharing: { sharing },
            recordingEvidence: { recordingEvidence },
            isCurrent: current
        ) {
            ranges,
            isWanted in
            #expect(commands.count == 1)
            requests += ranges
            wanted = isWanted
        }
    }
    controller.setEnabled(true)
    controller.toggle()
    #expect(requests.isEmpty)
    date = Date(timeIntervalSince1970: 106.875)
    controller.toggle()
    #expect(
        commands == ["$recall-context from 1970-01-01T00:01:40.125Z to 1970-01-01T00:01:46.875Z"]
    )
    #expect(requests == [Date(timeIntervalSince1970: 100.125)...date])
    let check = try #require(wanted)
    #expect(await check())
    controller.toggle()
    controller.cancelMarking()
    #expect(await check())
    recordingEvidence = false
    #expect(await check() == false)
    recordingEvidence = true
    sharing = .off
    #expect(await check() == false)
    sharing = .on
    available = false
    #expect(await check() == false)
    controller.refreshAvailability()
    available = true
    controller.refreshAvailability()
    #expect(await check() == false)
}

@MainActor
@Test func contextRangeDiscardCancelsPendingSavesEvenIfAnotherMarkIsOpen() throws {
    var date = Date(timeIntervalSince1970: 100)
    let controller = ContextRangeController(
        input: ContextRangeTestInput(),
        availability: { .ready },
        now: { date },
        uptime: { 0 },
        copy: { _ in true }
    )
    var wanted: (@MainActor () -> Bool)?
    controller.requestFrames = { _, current in wanted = current }
    controller.setEnabled(true)
    controller.toggle()
    date = date.addingTimeInterval(2)
    controller.toggle()
    let check = try #require(wanted)
    controller.toggle()
    #expect(check())
    controller.cancel()
    #expect(!check())
    #expect(!controller.active)
}

@MainActor
@Test func contextRangeSkipsFrameRequestsWhenSharingIsOffOrCopyFails() {
    var date = Date(timeIntervalSince1970: 100)
    var sharing = VisualSharingState.off
    var copies = 0
    var requests: [Int] = []
    let controller = ContextRangeController(
        input: ContextRangeTestInput(),
        availability: { .ready },
        now: { date },
        uptime: { 0 },
        copy: { _ in
            copies += 1; return copies != 3
        }
    )
    controller.requestFrames = { bounds, current in
        ContextRangeFrames.request(
            bounds,
            sharing: { sharing },
            recordingEvidence: { copies != 5 },
            isCurrent: current
        ) { _, _ in
            requests.append(copies)
        }
    }
    controller.setEnabled(true)
    for state in [VisualSharingState.off, .unavailable("Synthetic"), .on, .on, .on] {
        sharing = state
        controller.toggle()
        date = date.addingTimeInterval(1)
        controller.toggle()
    }
    #expect(copies == 5)
    #expect(requests == [4])
}

@MainActor
@Test func contextRangeDropsCompletionIfSuspendedDuringCopy() {
    var date = Date(timeIntervalSince1970: 100)
    var suspend: () -> Void = {}
    var copied = false
    let controller = ContextRangeController(
        input: ContextRangeTestInput(),
        availability: { .ready },
        now: { date },
        uptime: { 0 },
        copy: { _ in
            copied = true
            suspend()
            return true
        }
    )
    suspend = { [weak controller] in
        controller?.suspend()
        controller?.refreshAvailability()
    }
    controller.onCopied = { Issue.record("Stale copy flashed") }
    controller.requestFrames = { _, _ in Issue.record("Stale copy requested frames") }
    controller.setEnabled(true)
    controller.toggle()
    date = date.addingTimeInterval(1)
    controller.toggle()
    #expect(copied)
    #expect(controller.result == nil)
    #expect(controller.menu == .ready)
}

@MainActor
@Test func contextRangeExplainsWhyMarkingIsUnavailableBeforeInstallingInput() {
    let input = ContextRangeTestInput()
    var state = MenuState()
    var session = LifecycleCoordinator.SessionEvidence.needsCalibration
    var running = true
    var away = false
    let controller = ContextRangeController(
        input: input,
        availability: {
            .evaluate(state, running: running, away: away, session: session)
        },
        now: { Date(timeIntervalSince1970: 100) },
        uptime: { 0 },
        copy: { _ in
            Issue.record("Unexpected copy")
            return false
        }
    )
    controller.setEnabled(true)
    #expect(controller.guidance.contains("starting"))
    state.control.paused = true
    controller.refreshAvailability()
    #expect(controller.guidance.contains("Resume Recording"))
    state.control.paused = false
    state.lastTick = .needsPermission
    controller.refreshAvailability()
    #expect(controller.guidance.contains("Settings → Permissions"))
    #expect(controller.guidance.contains("Audio can still be recording"))
    state.lastTick = .failed("unavailable")
    controller.refreshAvailability()
    #expect(controller.guidance.contains("Time marking is unavailable"))
    state.lastTick = .recording
    state.isDatabaseOpen = true
    controller.refreshAvailability()
    #expect(controller.guidance.contains("next normal lock and unlock"))
    #expect(controller.menu == .off)
    session = .unavailable
    controller.toggle()
    #expect(controller.guidance.contains("verify this session"))
    #expect(!controller.canRetry)
    session = .confirmed
    away = true
    controller.toggle()
    away = false
    state.isAsleep = true
    controller.toggle()
    state.isAsleep = false
    state.isAway = true
    controller.toggle()
    state.isAway = false
    running = false
    controller.toggle()
    running = true
    state.isDatabaseOpen = false
    controller.toggle()
    #expect(input.starts == 0)
    state.isDatabaseOpen = true
    controller.refreshAvailability()
    #expect(controller.menu == .ready)
    #expect(controller.guidance.contains("Double-tap Fn"))
    controller.toggle()
    #expect(controller.active)
    session = .needsCalibration
    controller.toggle()
    #expect(controller.menu == .off)
    #expect(!controller.active)
    #expect(input.deliver == nil)
}

@MainActor
@Test func contextRangeRetryRechecksEligibilityAndRejectsFailedCallbacks() throws {
    let input = ContextRangeTestInput()
    input.installs = false
    var readiness = ContextRangeAvailability.ready
    var elapsed = 0.0
    var commands: [String] = []
    let controller = ContextRangeController(
        input: input,
        availability: { readiness },
        now: { Date(timeIntervalSince1970: 100 + elapsed) },
        uptime: { elapsed },
        copy: {
            commands.append($0)
            return true
        }
    )
    controller.retryMonitoring()
    #expect(input.starts == 0)
    controller.setEnabled(true)
    let stale = try #require(input.lastAttempt)
    #expect(input.deliver == nil)
    #expect(controller.canRetry)
    controller.refreshAvailability()
    #expect(input.starts == 1)
    controller.toggle()
    elapsed = 1
    controller.toggle()
    #expect(
        commands == ["$recall-context from 1970-01-01T00:01:40.000Z to 1970-01-01T00:01:41.000Z"]
    )
    controller.retryMonitoring()
    #expect(controller.canRetry)
    #expect(controller.result == nil)
    input.installs = true
    elapsed = 5
    controller.retryMonitoring()
    controller.retryMonitoring()
    #expect(input.starts == 3)
    #expect(!controller.canRetry)
    elapsed = 8
    stale(.fnDown(6)); stale(.fnUp(6.1)); stale(.fnDown(6.3)); stale(.fnUp(6.4))
    input.doubleTap(at: 4)
    #expect(!controller.active)
    input.doubleTap(at: 7)
    #expect(controller.active)
    #expect(commands.count == 1)
    controller.suspend()
    input.installs = false
    controller.refreshAvailability()
    #expect(controller.canRetry)
    readiness = .paused
    controller.retryMonitoring()
    #expect(controller.menu == .off)
    #expect(!controller.canRetry)
    #expect(input.starts == 4)
}
