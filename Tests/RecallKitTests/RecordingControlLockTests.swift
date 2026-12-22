import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallKit

private func startHelper(_ command: String, in folder: URL) throws -> TestProcess {
    var info = Dl_info()
    try #require(dladdr(#dsohandle, &info) != 0)
    var bundle = URL(fileURLWithPath: String(cString: try #require(info.dli_fname)))
    while bundle.pathComponents.count > 1, bundle.pathExtension != "xctest" {
        bundle.deleteLastPathComponent()
    }
    return try TestProcess(
        bundle.deletingLastPathComponent().appendingPathComponent("RecallTestHelper"),
        [command, folder.path, folder.path, folder.path]
    )
}

private func savedControl(_ state: RecordingState = RecordingState()) throws -> RecordingControl {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    try control.write(state)
    return control
}

private func remove(_ control: RecordingControl) {
    try? FileManager.default.removeItem(at: control.dataDirectory)
}

private func update(
    _ control: RecordingControl,
    interruptedAt step: RecordingControl.SaveStep,
    by other: (inout RecordingState) -> Void,
    _ change: (inout RecordingState) -> Void
) throws -> RecordingState {
    var interrupted = false
    return try control.update(
        reaching: { reached in
            guard reached == step, !interrupted else { return }
            interrupted = true
            do {
                try control.update(other)
            } catch {
                Issue.record(error)
            }
        },
        change
    )
}

@Test(.timeLimit(.minutes(10)))
func twoProcessesChangingDifferentSwitchesLoseNothing() async throws {
    let control = try savedControl()
    defer { remove(control) }

    let running = try ["pause-often", "call-mode-often"].map {
        try startHelper($0, in: control.dataDirectory)
    }
    defer { running.forEach { $0.stop() } }
    var answers: [String] = []
    for process in running { answers.append(try await process.finish().output) }

    let nothingLost = "lost 0, refused stops 0, stuck starts 0\nok\n"
    #expect(answers == [nothingLost, nothingLost])
    let names = try FileManager.default.contentsOfDirectory(atPath: control.dataDirectory.path)
    #expect(names.sorted() == ["control.json", "control.json.lock"])
}

@Test func aBusyLockNeverStopsAPauseButStopsAResume() throws {
    let control = try savedControl(RecordingState(callMode: true))
    defer { remove(control) }
    let quit = AppRequest(kind: .quit, requestedAt: Date(timeIntervalSince1970: 1_800_000_000))

    try ProcessLock.withControlLock(in: control.dataDirectory, timeout: 1) { () throws in
        #expect(try control.update { $0.paused = true }.paused)
        #expect(try control.read() == RecordingState(paused: true, callMode: true))

        #expect(try !control.update { $0.callMode = false }.callMode)
        #expect(try !control.update { $0.visualRecordEnabled = false }.visualRecordEnabled)
        let stopped = RecordingState(paused: true, visualRecordEnabled: false)
        #expect(throws: RecordingControlError.self) { try control.update { $0.paused = false } }
        #expect(throws: RecordingControlError.self) { try control.update { $0.callMode = true } }
        #expect(throws: RecordingControlError.self) {
            try control.update { $0.visualRecordEnabled = true }
        }
        #expect(try control.read() == stopped)
        #expect(try control.update { $0.request = quit }.request == quit)
    }

    try control.update { $0.paused = false }
    #expect(try !control.read().paused)
}

@Test func aBusyLockDoesNotTellPeopleToDeleteThePause() throws {
    let control = try savedControl(RecordingState(paused: true))
    defer { remove(control) }

    try ProcessLock.withControlLock(in: control.dataDirectory, timeout: 1) {
        let error = #expect(throws: RecordingControlError.self) {
            try control.update { $0.paused = false }
        }
        #expect(error?.description.contains("Try again.") == true)
        #expect(error?.description.contains("Delete") == false)
    }
}

@Test func aBusyLockDoesNotShortenAPause() throws {
    let control = try savedControl(RecordingState(paused: true))
    defer { remove(control) }

    try ProcessLock.withControlLock(in: control.dataDirectory, timeout: 1) { () throws in
        #expect(throws: RecordingControlError.self) {
            try control.update { $0.pause(until: Date().addingTimeInterval(900)) }
        }
        #expect(try control.read() == RecordingState(paused: true))
    }
}

@Test func aPauseFromAVersionWithoutTheLockIsKept() throws {
    let control = try savedControl(RecordingState(callMode: true))
    defer { remove(control) }
    var interrupted = false

    try control.update { state in
        if !interrupted {
            interrupted = true
            try? control.write(RecordingState(paused: true, callMode: true))
        }
        state.callMode = false
    }

    #expect(try control.read() == RecordingState(paused: true))
}

@Test(
    arguments: [RecordingControl.SaveStep.waiting, .changed, .saved],
    [
        RecordingState(), RecordingState(paused: true),
        RecordingState(paused: true, pausedUntil: Date(timeIntervalSince1970: 1_800_000_900)),
    ]
)
func aLaterPauseBeatsAnEarlierResume(
    step: RecordingControl.SaveStep,
    start: RecordingState
) throws {
    let control = try savedControl(start)
    defer { remove(control) }

    #expect(throws: RecordingControlError.self) {
        try update(control, interruptedAt: step, by: { $0.paused = true }) { $0.paused = false }
    }

    #expect(try control.read() == RecordingState(paused: true))
}

@Test(arguments: [RecordingControl.SaveStep.waiting, .changed, .saved])
func aLaterPauseWithAnotherChangeBeatsAnEarlierResume(step: RecordingControl.SaveStep) throws {
    let control = try savedControl(RecordingState(paused: true, callMode: true))
    defer { remove(control) }

    #expect(throws: RecordingControlError.self) {
        try update(
            control,
            interruptedAt: step,
            by: {
                $0.paused = true
                $0.callMode = false
            }
        ) { $0.paused = false }
    }

    #expect(try control.read() == RecordingState(paused: true))
}

@Test(arguments: [RecordingControl.SaveStep.waiting, .changed, .saved], [false, true])
func aLaterCallModeOffBeatsAnEarlierOn(step: RecordingControl.SaveStep, start: Bool) throws {
    let control = try savedControl(RecordingState(callMode: start))
    defer { remove(control) }

    #expect(throws: RecordingControlError.self) {
        try update(control, interruptedAt: step, by: { $0.callMode = false }) {
            $0.callMode = true
        }
    }

    #expect(try control.read() == RecordingState())
}

@Test(arguments: [RecordingControl.SaveStep.waiting, .changed, .saved], [false, true])
func aLaterPictureOffBeatsAnEarlierOn(step: RecordingControl.SaveStep, start: Bool) throws {
    let control = try savedControl(RecordingState(visualRecordEnabled: start))
    defer { remove(control) }

    #expect(throws: RecordingControlError.self) {
        try update(control, interruptedAt: step, by: { $0.visualRecordEnabled = false }) {
            $0.visualRecordEnabled = true
        }
    }

    #expect(try control.read() == RecordingState(visualRecordEnabled: false))
}

@Test(
    arguments: [RecordingControl.SaveStep.waiting, .changed, .saved],
    OwnWindowRecording.allCases
)
func aLaterOwnWindowsOffBeatsAnEarlierOn(
    step: RecordingControl.SaveStep,
    start: OwnWindowRecording
) throws {
    var state = RecordingState()
    state.ownWindows = start
    let control = try savedControl(state)
    defer { remove(control) }

    #expect(throws: RecordingControlError.self) {
        try update(control, interruptedAt: step, by: { $0.ownWindows = .off }) {
            $0.ownWindows = .always
        }
    }

    #expect(try control.read() == RecordingState())
}

@Test func aBusyLockStillLetsOneTrialSwitchTurnOff() throws {
    let bothOn = VisualTrial(steadySampling: true, keepUnreadAddressLocally: true)
    let switches: [WritableKeyPath<VisualTrial, Bool>] = [
        \.steadySampling, \.keepUnreadAddressLocally,
    ]
    for turnedOff in switches {
        var state = RecordingState()
        state.visualTrial = bothOn
        let control = try savedControl(state)
        defer { remove(control) }
        var expected = state
        expected.visualTrial[keyPath: turnedOff] = false

        try ProcessLock.withControlLock(in: control.dataDirectory, timeout: 1) { () throws in
            try control.update { $0.visualTrial[keyPath: turnedOff] = false }
            #expect(throws: RecordingControlError.self) {
                try control.update { $0.visualTrial[keyPath: turnedOff] = true }
            }
        }

        #expect(try control.read() == expected)
    }
}

@Test func aBusyLockStillLetsOwnWindowsRecordLess() throws {
    var state = RecordingState()
    state.ownWindows = .always
    let control = try savedControl(state)
    defer { remove(control) }

    try ProcessLock.withControlLock(in: control.dataDirectory, timeout: 1) { () throws in
        #expect(try control.update { $0.ownWindows = .whileMarking }.ownWindows == .whileMarking)
        #expect(throws: RecordingControlError.self) {
            try control.update { $0.ownWindows = .always }
        }
        #expect(try control.update { $0.ownWindows = .off }.ownWindows == .off)
        #expect(throws: RecordingControlError.self) {
            try control.update { $0.ownWindows = .whileMarking }
        }
    }

    #expect(try control.read() == RecordingState())
}

@Test func aBusyLockStillLetsRecordingMoreTurnOff() throws {
    var state = RecordingState()
    state.ownWindowsMore = true
    let control = try savedControl(state)
    defer { remove(control) }

    try ProcessLock.withControlLock(in: control.dataDirectory, timeout: 1) { () throws in
        #expect(try !control.update { $0.ownWindowsMore = false }.ownWindowsMore)
        #expect(throws: RecordingControlError.self) {
            try control.update { $0.ownWindowsMore = true }
        }
    }

    #expect(try control.read() == RecordingState())
}

@Test(arguments: [RecordingControl.SaveStep.waiting, .changed, .saved], [false, true])
func aPauseAndAnUnrelatedChangeAreBothSaved(
    step: RecordingControl.SaveStep,
    lockIsBusy: Bool
) throws {
    let control = try savedControl(RecordingState(callMode: true))
    defer { remove(control) }
    let change = {
        let saved = try update(control, interruptedAt: step, by: { $0.callMode = false }) {
            $0.paused = true
        }
        #expect(saved == RecordingState(paused: true))
    }

    if lockIsBusy {
        try ProcessLock.withControlLock(in: control.dataDirectory, timeout: 1) { try change() }
    } else {
        try change()
    }

    #expect(try control.read() == RecordingState(paused: true))
}

@Test func aSavedResumeKeepsAnUnrelatedChangeMadeRightAfter() throws {
    let control = try savedControl(RecordingState(paused: true, callMode: true))
    defer { remove(control) }

    let saved = try update(control, interruptedAt: .saved, by: { $0.callMode = false }) {
        $0.paused = false
    }

    #expect(saved == RecordingState())
    #expect(try control.read() == RecordingState())
}

@Test func aLockFileThatCannotBeUsedStillAllowsAPause() throws {
    let control = try savedControl()
    defer { remove(control) }
    try FileManager.default.createDirectory(
        at: control.dataDirectory.appendingPathComponent("control.json.lock"),
        withIntermediateDirectories: false
    )

    #expect(try control.update { $0.paused = true }.paused)
    #expect(try control.read().paused)
    #expect(throws: RecordingControlError.self) { try control.update { $0.paused = false } }
}

@Test(.timeLimit(.minutes(10)))
func aProcessThatDiesHoldingTheLockLetsItGo() async throws {
    let control = try savedControl(RecordingState(paused: true))
    defer { remove(control) }
    let held = control.dataDirectory.appendingPathComponent("held").path
    let process = try startHelper("hold-control-lock", in: control.dataDirectory)
    defer { process.stop() }
    try await waitFor(within: 300) { FileManager.default.fileExists(atPath: held) }
    try #require(FileManager.default.fileExists(atPath: held))

    #expect(throws: RecordingControlError.self) { try control.update { $0.paused = false } }
    process.stop()
    #expect(try await process.finish().status == SIGKILL)

    try control.update { $0.paused = false }
    #expect(try !control.read().paused)
}

@MainActor
@Test func lockingTheScreenStopsCallModeThatIsStillBeingTurnedOn() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    var locked = false

    #expect(throws: RecordingControlError.self) {
        try rig.control.update(reaching: { step in
            guard step == .waiting, !locked else { return }
            locked = true
            rig.system.send(.lock)
        }) { $0.callMode = true }
    }

    #expect(locked)
    #expect(try !rig.control.read().callMode)
    await rig.coordinator.idle()
    await rig.finish()
}
